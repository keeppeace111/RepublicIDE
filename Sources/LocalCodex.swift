import Darwin
import Foundation

enum CodexStatus: Equatable { case missing, signedOut, apiKey, signedIn, unavailable }

/// The only credential interface is the official CLI. Never read auth.json or
/// the system credential store, and never copy a login URL to the application log.
final class LocalCodex {
    let executable: URL?

    init(path: String = "") {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var choices = [String]()
        if path.isEmpty {
            for root in ["/Applications", home + "/Applications"] {
                for app in ["ChatGPT", "Codex"] {
                    let base = root + "/" + app + ".app/Contents/Resources/"
                    choices += [base + "codex-cli/bin/codex", base + "codex"]
                }
            }
            choices += [
                "/opt/homebrew/bin/codex", "/usr/local/bin/codex", home + "/.local/bin/codex",
                home + "/.npm-global/bin/codex", home + "/.volta/bin/codex",
            ]
            let pathDirs = ProcessInfo.processInfo.environment["PATH"] ?? ""
            choices += pathDirs.split(separator: ":").filter { $0.hasPrefix("/") }.map { String($0) + "/codex" }
        } else {
            // A user-selected binary never silently falls back to a different one.
            choices = [(path as NSString).expandingTildeInPath]
        }
        executable =
            choices.compactMap { path -> URL? in
                guard path.hasPrefix("/"), (path as NSString).lastPathComponent == "codex" else { return nil }
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue,
                    FileManager.default.isExecutableFile(atPath: path)
                else { return nil }
                return URL(fileURLWithPath: path)
            }.first
    }

    @discardableResult
    func status(_ done: @escaping (CodexStatus) -> Void) -> KitAIJob {
        let task = CodexCommand(executable)
        task.perform({ (try? task.checkLogin()) ?? .unavailable }, done)
        return task
    }

    @discardableResult
    func login(_ done: @escaping (Result<Void, Error>) -> Void) -> KitAIJob {
        let task = CodexCommand(executable)
        task.perform(
            {
                Result<Void, Error> {
                    // The CLI opens the system browser and owns the loopback callback.
                    // Its stdout/stderr may contain a one-time authorization URL.
                    let result = try task.run(["login"], timeout: 300)
                    guard result.code == 0, try task.checkLogin() == .signedIn else {
                        throw KitAIFailure("未完成 ChatGPT 授权。请检查浏览器中的登录页面后重试。")
                    }
                }
            }, done)
        return task
    }

    func send(
        history: [KitAIExchange], question: String, attachment: (name: String, text: String)?,
        complete: @escaping (Result<String, Error>) -> Void
    ) throws -> KitAIJob {
        let lines = try KitAIProtocol.messages(history: history, question: question, attachment: attachment)
        var input = Data((KitAIProtocol.system + "\n" + KitAIProtocol.modelContext(.codex, nil) + "\n以下为当前对话，请回答最后一个用户问题。仅输出回复正文。\n").utf8)
        input.append(try JSONEncoder().encode(lines))
        let task = CodexCommand(executable)
        task.perform(
            {
                Result<String, Error> {
                    guard try task.checkLogin() == .signedIn else {
                        throw KitAIFailure("请先使用 ChatGPT 账号登录本机 Codex。")
                    }
                    let args = [
                        "exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
                        "--sandbox", "read-only", "--web-search", "disabled", "--no-subagents",
                        "--no-read-memories", "--color", "never",
                        "-c", "features.shell_tool=false", "-c", "forced_login_method=\"chatgpt\"", "-",
                    ]
                    let result = try task.run(args, input: input, timeout: 240)
                    guard result.code == 0 else {
                        throw KitAIFailure("本机 Codex 未完成对话。请检查账号额度、网络连接和 Codex CLI 版本。")
                    }
                    let reply = String(decoding: result.output, as: UTF8.self).trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    guard !reply.isEmpty else { throw KitAIFailure("Codex 没有返回可显示的内容。") }
                    let limit = KitAIProtocol.replyLimit
                    return reply.utf8.count > limit
                        ? String(decoding: reply.utf8.prefix(limit), as: UTF8.self) + "\n\n［回复已截断，请缩小请求范围。］"
                        : reply
                }
            }, complete)
        return task
    }
}

final class CodexCommand: KitAIJob, @unchecked Sendable {
    private let program: URL?
    private let lock = NSLock()
    private var stopped = false
    private var active: Process?
    init(_ url: URL?) { program = url }

    func cancel() {
        lock.withLock {
            stopped = true
            if let active, active.isRunning { active.terminate() }
        }
    }

    func perform<T>(_ operation: @escaping () -> T, _ done: @escaping (T) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let outcome = operation()
            DispatchQueue.main.async { [self] in
                guard !lock.withLock({ stopped }) else { return }
                done(outcome)
            }
        }
    }

    func checkLogin() throws -> CodexStatus {
        guard program != nil else { return .missing }
        let info = try run(["login", "status"], timeout: 12)
        let text = String(decoding: info.output, as: UTF8.self).lowercased()
        if text.contains("not logged in") || text.contains("not signed in") { return .signedOut }
        guard info.code == 0 else { return .unavailable }
        if text.contains("api key") || text.contains("api_key") { return .apiKey }
        if text.contains("logged in using chatgpt") || text.contains("logged in with chatgpt") { return .signedIn }
        return .unavailable
    }

    static func environment(_ url: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in env.keys
        where key.hasPrefix("OPENAI_") || key.hasPrefix("KITEDESK_")
            || (key.hasPrefix("CODEX_") && key != "CODEX_HOME")
            || ["SSH_AUTH_SOCK", "SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "BASH_ENV", "ENV", "NODE_OPTIONS"].contains(
                key)
        { env.removeValue(forKey: key) }
        env["PATH"] = [
            url.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin", env["PATH"] ?? "/usr/bin",
        ].joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        return env
    }

    // Nonblocking stdin and stdout on a worker. A child that neither reads
    // input nor closes its pipe must not wedge cancel or stall the main run loop.
    func run(_ args: [String], input: Data? = nil, timeout: TimeInterval) throws -> (code: Int32, output: Data) {
        guard let program else { throw KitAIFailure("未找到本机 Codex，请先选择程序或安装 Codex CLI。") }
        let fm = FileManager.default
        let cwd = fm.temporaryDirectory.appendingPathComponent("KiteCodex-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: cwd) }
        let child = Process()
        child.executableURL = program
        child.currentDirectoryURL = cwd
        child.environment = Self.environment(program)
        child.arguments = args
        let writer = input == nil ? nil : Pipe()
        let reader = args == ["login"] ? nil : Pipe()
        child.standardInput = writer?.fileHandleForReading ?? FileHandle.nullDevice
        child.standardOutput = reader?.fileHandleForWriting ?? FileHandle.nullDevice
        child.standardError = args == ["login", "status"] ? reader?.fileHandleForWriting : FileHandle.nullDevice
        let writeFD = writer?.fileHandleForWriting.fileDescriptor ?? -1
        let readFD = reader?.fileHandleForReading.fileDescriptor ?? -1
        for fd in [readFD, writeFD] where fd >= 0 {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw KitAIFailure("无法准备 Codex 数据通道。") }
        }
        if writeFD >= 0 { _ = fcntl(writeFD, F_SETNOSIGPIPE, 1) }
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            do { try child.run() } catch { throw KitAIFailure("无法启动本机 Codex，请检查程序路径和运行权限。") }
            active = child
        }
        try? reader?.fileHandleForWriting.close()
        try? writer?.fileHandleForReading.close()
        defer {
            try? writer?.fileHandleForWriting.close()
            try? reader?.fileHandleForReading.close()
            lock.withLock {
                if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
                active = nil
            }
            child.waitUntilExit()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var offset = 0
        var output = Data()
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            if lock.withLock({ stopped }) { throw CancellationError() }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw KitAIFailure("Codex 响应超时，请重试。") }
            let running = child.isRunning
            if let input, offset < input.count, running {
                let n = input.withUnsafeBytes { buffer in
                    Darwin.write(writeFD, buffer.baseAddress!.advanced(by: offset), min(8192, input.count - offset))
                }
                if n > 0 {
                    offset += n
                    if offset == input.count { try? writer?.fileHandleForWriting.close() }
                } else if n < 0 && errno != EINTR && errno != EAGAIN {
                    throw KitAIFailure("本机 Codex 提前关闭输入，请检查 CLI 版本。")
                }
            }
            if readFD >= 0 {
                let n = bytes.withUnsafeMutableBytes { Darwin.read(readFD, $0.baseAddress!, $0.count) }
                if n > 0 {
                    guard output.count + n <= 1024 * 1024 else { throw KitAIFailure("Codex 回复超过 1 MB，已停止接收。") }
                    output.append(contentsOf: bytes.prefix(n))
                    continue
                }
                if n < 0 && errno == EINTR { continue }
            }
            if !running { break }
            Thread.sleep(forTimeInterval: (input?.count ?? 0) > offset ? 0.004 : 0.05)
        }
        return (child.terminationStatus, output)
    }
}
