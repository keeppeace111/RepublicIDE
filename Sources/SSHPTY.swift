import Darwin
import Foundation

private struct KitPTYFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
    init(_ operation: String, _ code: Int32) {
        errorDescription = operation + " · " + String(cString: strerror(code))
    }
}

// Main-thread façade. There is no production path to a local shell. The PTY is
// always attached to /usr/bin/ssh, with a separate channel from the SFTP client.
final class SSHPTY {
    var onOutput: ((Data) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onStage: ((String) -> Void)?
    private var session: KitPTYSession?
    private var generation: UInt64 = 0
    private var queuedBytes = 0
    var isRunning: Bool { session != nil }

    func start(profile: SSHProfile, directory: String?, columns: Int, rows: Int, manualNode: Bool = false) throws {
        let spec = try Self.ssh(profile, directory, manualNode: manualNode)
        try launch(
            "/usr/bin/ssh", arguments: spec.options, environment: spec.environment, columns: columns, rows: rows,
            broker: spec.broker, nodeLogin: spec.nodeLogin)
    }

    // sshd runs its command via the account's shell. A selected path is never
    // parsed by a local shell; quote each apostrophe, including trailing ones.
    static func command(for directory: String) throws -> String {
        guard !directory.isEmpty, !directory.utf8.contains(0), directory.utf8.count <= 65536 else {
            throw KitPTYFailure("终端路径为空、过长或含有无效字符")
        }
        let path = directory.hasPrefix("/") ? directory : "./" + directory
        return "cd " + SSHLaunch.shellWord(path) + " && exec \"$SHELL\" -i"
    }

    private static func ssh(_ profile: SSHProfile, _ directory: String?, manualNode: Bool = false) throws
        -> SSHLaunch
    {
        var remoteCommand: String?
        if let path = directory, !path.isEmpty, path != ".", path != "~" {
            remoteCommand = try command(for: path)
        }
        return try SSHLaunch(
            profile: profile, terminal: true, terminalCommand: remoteCommand, manualNode: manualNode)
    }

    #if SFTP_TEST
        func startTest(
            shell: String, arguments: [String], columns: Int, rows: Int,
            nodeLogin: GatewayAuthentication? = nil
        ) throws {
            var env = ProcessInfo.processInfo.environment
            env["SHELL"] = shell
            env["PS1"] = "KITE-TEST> "
            env.removeValue(forKey: "ENV")
            env.removeValue(forKey: "BASH_ENV")
            try launch(
                shell, arguments: arguments, environment: env, columns: columns, rows: rows, nodeLogin: nodeLogin)
        }
        static func testArguments(_ profile: SSHProfile, dir: String?) throws -> [String] {
            try ssh(profile, dir).options
        }
    #endif

    private func launch(
        _ executable: String, arguments: [String], environment: [String: String], columns: Int, rows: Int,
        broker: SSHPasswordBroker? = nil, nodeLogin: GatewayAuthentication? = nil
    ) throws {
        guard session == nil else { throw KitPTYFailure("此终端已连接，请先断开") }
        var env = environment
        env["TERM"] = "xterm-256color"
        env["TERM_PROGRAM"] = "RepublicIDE"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env.removeValue(forKey: "COLUMNS")
        env.removeValue(forKey: "LINES")
        let next = try KitPTYSession(executable, arguments, env, columns, rows)
        next.broker = broker
        next.nodeLogin = nodeLogin
        broker?.activate(pid: next.pid)
        generation &+= 1
        let current = generation
        queuedBytes = 0
        session = next
        nodeLogin?.onStage = { [weak self] label in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current, self.session != nil else { return }
                self.onStage?(label)
            }
        }
        next.output = { [weak self] bytes in
            guard let self, self.generation == current, self.session != nil else { return }
            self.onOutput?(bytes)
        }
        next.exit = { [weak self] code in
            guard let self, self.generation == current else { return }
            self.session = nil
            self.queuedBytes = 0
            self.onExit?(code)
        }
        next.begin()
    }

    func resize(columns: Int, rows: Int) { session?.resize(columns, rows) }
    func send(_ data: Data) {
        guard let session, !data.isEmpty else { return }
        // Never split a single paste because input cannot keep up. Cap outstanding
        // data to bound memory when the SSH peer is not consuming terminal input.
        guard data.count <= 4 * 1024 * 1024 - queuedBytes else {
            onOutput?(Data([7]))
            return
        }
        let count = data.count
        let current = generation
        queuedBytes += count
        session.enqueue(data) { [weak self] in
            guard let self, self.generation == current, self.session != nil else { return }
            self.queuedBytes -= count
        }
    }
    func stop() {
        let old = session
        session = nil
        queuedBytes = 0
        old?.shutdown()
    }
    deinit { session?.shutdown() }
}

// The child reopens the slave using a posix_spawn file action after SETSID.
// This gives ssh a real controlling terminal while avoiding fork+Swift inside
// a multithreaded AppKit process. All inherited project/network descriptors are
// closed in the child. Keep a slave reference until exit to drain the final bytes.
private final class KitPTYSession: @unchecked Sendable {
    var output: ((Data) -> Void)?
    var exit: ((Int32) -> Void)?
    private let queue = DispatchQueue(label: "app.kitedesk.pty.io", qos: .userInitiated)
    let pid: pid_t
    var broker: SSHPasswordBroker?
    var nodeLogin: GatewayAuthentication?
    private let master, slave, writer: Int32
    private var reader: DispatchSourceRead!
    private var writable: DispatchSourceWrite!
    private var watcher: DispatchSourceProcess!
    private var reading = false, writing = false
    private var stopping = false, finished = false
    private var result: Int32?
    private var outgoing = Data()
    private var loginTimer = 0
    private var acknowledgements: [() -> Void] = []

    private static func size(_ columns: Int, _ rows: Int) -> winsize {
        winsize(
            ws_row: UInt16(clamping: max(1, rows)), ws_col: UInt16(clamping: max(1, columns)), ws_xpixel: 0,
            ws_ypixel: 0)
    }
    init(_ executable: String, _ args: [String], _ env: [String: String], _ columns: Int, _ rows: Int) throws {
        var input: Int32 = -1
        var tty: Int32 = -1
        var output: Int32 = -1
        var transfer = false
        defer {
            if !transfer {
                for fd in [input, tty, output] where fd >= 0 { Darwin.close(fd) }
            }
        }
        var size = Self.size(columns, rows)
        var name = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard openpty(&input, &tty, &name, nil, &size) == 0 else { throw KitPTYFailure("无法打开伪终端", errno) }
        output = dup(input)
        guard output >= 0, fcntl(input, F_SETFL, O_NONBLOCK) != -1 else { throw KitPTYFailure("无法配置伪终端", errno) }
        for fd in [input, tty, output] {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 else { throw KitPTYFailure("无法设置终端描述符", errno) }
        }
        _ = fcntl(output, F_SETNOSIGPIPE, 1)
        var term = termios()
        if tcgetattr(tty, &term) == 0 {
            term.c_iflag |= tcflag_t(IUTF8)
            _ = tcsetattr(tty, TCSANOW, &term)
        }

        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        func check(_ code: Int32) throws { if code != 0 { throw KitPTYFailure("终端启动失败", code) } }
        try check(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        var mask: sigset_t = 0
        var defaults: sigset_t = 0
        sigemptyset(&mask)
        sigemptyset(&defaults)
        for sig in [SIGPIPE, SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGCHLD, SIGTSTP, SIGTTIN, SIGTTOU, SIGWINCH] {
            sigaddset(&defaults, sig)
        }
        try check(posix_spawnattr_setsigmask(&attr, &mask))
        try check(posix_spawnattr_setsigdefault(&attr, &defaults))
        try check(
            posix_spawnattr_setflags(
                &attr,
                Int16(
                    POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGMASK
                        | POSIX_SPAWN_SETSIGDEF)))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, &name, O_RDWR, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO))
        let strings: [String] = [executable] + args
        let entries: [String] = env.map { $0.key + "=" + $0.value }
        var argv = strings.map { strdup($0) } + [nil]
        var envp = entries.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard !argv.dropLast().contains(where: { $0 == nil }), !envp.dropLast().contains(where: { $0 == nil })
        else {
            throw KitPTYFailure("终端启动内存不足")
        }
        var child: pid_t = 0
        try check(posix_spawn(&child, executable, &actions, &attr, &argv, &envp))
        pid = child
        master = input
        slave = tty
        writer = output
        transfer = true
    }

    func begin() {
        let readFD = master
        let writeFD = writer
        reader = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
        reader.setEventHandler { [weak self] in self?.readOutput() }
        reader.setCancelHandler { Darwin.close(readFD) }
        writable = DispatchSource.makeWriteSource(fileDescriptor: writeFD, queue: queue)
        writable.setEventHandler { [weak self] in self?.writeInput() }
        writable.setCancelHandler { Darwin.close(writeFD) }
        watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        // Strongly retain this session through asynchronous termination and reap.
        watcher.setEventHandler { [self] in collect() }
        reader.resume()
        watcher.resume()
        if nodeLogin != nil { queue.async { [weak self] in self?.watchLogin() } }
    }
    // The guard runs on the login queue. An interactive confirmation blocks
    // this queue until answered, then renews the timer before it can fire.
    private func watchLogin() {
        guard let auth = nodeLogin, !auth.ready, !finished && !stopping else { return }
        loginTimer += 1
        let ticket = loginTimer
        queue.asyncAfter(deadline: .now() + auth.timeout) { [weak self] in
            guard let self, self.loginTimer == ticket, let auth = self.nodeLogin, !auth.ready,
                !self.stopping, !self.finished, self.result == nil
            else { return }
            let notice = Data(("\r\n" + auth.timeoutMessage + "\r\n").utf8)
            DispatchQueue.main.async { [self] in self.output?(notice) }
            self.terminate()
        }
    }
    func resize(_ columns: Int, _ rows: Int) {
        queue.async { [self] in
            if stopping || finished || result != nil { return }
            var size = Self.size(columns, rows)
            // Changing the tty normally signals the foreground job. An SSH
            // client spawned from a GUI may not own that group. Notify our
            // live child too, including a manual re-sync at unchanged size.
            if ioctl(master, TIOCSWINSZ, &size) == 0 || ioctl(slave, TIOCSWINSZ, &size) == 0 {
                _ = Darwin.kill(pid, SIGWINCH)
            }
        }
    }

    func enqueue(_ data: Data, acknowledged: @escaping () -> Void) {
        queue.async { [self] in
            guard !stopping && !finished && result == nil else { return }
            // Never let keystrokes/pastes answer an in-progress private
            // authentication request or leak into the next shell.
            if nodeLogin?.ready == false {
                DispatchQueue.main.async { acknowledged() }
                return
            }
            outgoing.append(data)
            acknowledgements.append(acknowledged)
            if !writing { writeInput() }
        }
    }
    private func writeInput() {
        guard !stopping && !finished && result == nil else { return }
        while !outgoing.isEmpty {
            let n = outgoing.withUnsafeBytes { Darwin.write(writer, $0.baseAddress, min($0.count, 16384)) }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if !writing {
                    writing = true
                    writable.resume()
                }
                return
            }
            guard n > 0 else {
                terminate()
                return
            }
            outgoing.removeFirst(n)
        }
        if writing {
            writing = false
            writable.suspend()
        }
        let done = acknowledgements
        acknowledgements = []
        DispatchQueue.main.async { done.forEach { $0() } }
    }

    private func writeLogin(_ reply: Data) throws {
        // The SSH client owns a raw TTY at this point. Do not write a
        // credential if it has restored ECHO or the connection has ended.
        var term = termios()
        guard !stopping, result == nil, tcgetattr(slave, &term) == 0,
            term.c_lflag & tcflag_t(ECHO) == 0
        else {
            throw KitPTYFailure("节点验证通道已关闭，已停止自动输入")
        }
        try reply.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(writer, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw KitPTYFailure("节点验证通道无法写入") }
                offset += n
            }
        }
    }

    private func readOutput() {
        guard !finished && !reading && !stopping else { return }
        var buffer = [UInt8](repeating: 0, count: 32768)
        var used = 0
        while used < buffer.count {
            let n = buffer.withUnsafeMutableBytes {
                Darwin.read(master, $0.baseAddress!.advanced(by: used), $0.count - used)
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            used += n
        }
        var data = Data(buffer.prefix(used))
        if used > 0, let auth = nodeLogin, !auth.ready {
            do {
                let previous = auth.stage
                data = try auth.feed(data) { try self.writeLogin($0) }
                if previous != auth.stage || auth.stage == "验证节点身份" { watchLogin() }
            } catch {
                let failure = Data(("\r\n" + error.localizedDescription + "\r\n").utf8)
                DispatchQueue.main.async { [self] in output?(failure) }
                terminate()
                return
            }
        }
        if !data.isEmpty {
            // Backpressure happens at the PTY. At most one delivery waits for AppKit.
            let chunk = data
            reading = true
            reader.suspend()
            DispatchQueue.main.async { [self] in
                output?(chunk)
                queue.async { [self] in
                    guard !finished else { return }
                    reading = false
                    reader.resume()
                    if result != nil { readOutput() }
                }
            }
        } else if result != nil {
            finish()
        }
    }

    private func collect() {
        guard !finished && result == nil else { return }
        var raw: Int32 = 0
        var reap: pid_t
        repeat { reap = waitpid(pid, &raw, WNOHANG) } while reap == -1 && errno == EINTR
        if reap == 0 {
            queue.asyncAfter(deadline: .now() + 0.02) { [self] in collect() }
            return
        }
        let sig = raw & 0x7f
        result = reap < 0 ? -1 : (sig == 0 ? ((raw >> 8) & 255) : 128 + sig)
        if stopping { finish() } else if !reading { readOutput() }
    }

    func shutdown() {
        nodeLogin?.cancel()
        queue.async { [self] in terminate() }
    }
    private func terminate() {
        guard !stopping && !finished else { return }
        stopping = true
        if result != nil {
            finish()
            return
        }
        // The child is a new session leader. Signal only this group. Until reaped,
        // the child's PID cannot be reused. All reap and signal calls share queue.
        _ = kill(-pid, SIGHUP)
        _ = kill(pid, SIGTERM)
        queue.asyncAfter(deadline: .now() + 0.75) { [self] in
            guard !finished && result == nil else { return }
            _ = kill(-pid, SIGKILL)
            _ = kill(pid, SIGKILL)
            collect()
        }
    }
    private func finish() {
        guard !finished, let code = result else { return }
        finished = true
        if reading { reader.resume() }
        if !writing { writable.resume() }
        reader.cancel()
        writable.cancel()
        watcher.cancel()
        watcher = nil
        Darwin.close(slave)
        outgoing = Data()
        acknowledgements = []
        DispatchQueue.main.async { [self] in exit?(code) }
    }
}
