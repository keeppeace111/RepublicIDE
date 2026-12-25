// Launched by OpenSSH as a separate, short-lived GUI process. Only the answer
// goes to OpenSSH's private stdout pipe. Nothing is logged or saved here.
import AppKit
import CryptoKit

private func automaticReply(_ prompt: String, _ owner: pid_t) -> Bool {
    guard let file = ProcessInfo.processInfo.environment["KITEDESK_AUTH_PIPE"],
        file.hasPrefix("/tmp/kd-ssh-"), file.hasSuffix("/requests"),
        prompt.hasSuffix("'s password: ") || prompt.hasSuffix("'s password:"),
        !prompt.contains("\n"), !prompt.contains("\r"), prompt.utf8.count <= 4096
    else { return false }
    let dir = (file as NSString).deletingLastPathComponent
    var info = Darwin.stat()
    guard lstat(dir, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
        info.st_mode & 0o077 == 0
    else { return false }
    let fd = Darwin.open(file, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { Darwin.close(fd) }
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO, info.st_uid == getuid(),
        fcntl(fd, F_SETNOSIGPIPE, 1) == 0
    else { return false }
    let receiver = Curve25519.KeyAgreement.PrivateKey()
    let pub = receiver.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    let id = SHA256.hash(data: Data(prompt.utf8)).map { String(format: "%02x", $0) }.joined()
    let reply = dir + "/\(getpid())-" + id + "-" + pub
    guard mkfifo(reply, 0o600) == 0 else { return false }
    defer { _ = unlink(reply) }
    let input = Darwin.open(reply, O_RDWR | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard input >= 0 else { return false }
    defer { Darwin.close(input) }
    let message = Data("\(getpid()) \(input) \(id) \(pub)\n".utf8)
    guard message.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, $0.count) }) == message.count else {
        return false
    }
    var pending = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
    let until = ProcessInfo.processInfo.systemUptime + 60
    var packet = Data()
    var buf = [UInt8](repeating: 0, count: 1200)
    while getppid() == owner && ProcessInfo.processInfo.systemUptime < until && packet.count < 1200 {
        let rc = poll(&pending, 1, 400)
        if rc < 0 && errno != EINTR { return false }
        if rc <= 0 { continue }
        let n = Darwin.read(input, &buf, buf.count)
        if n <= 0 { return false }
        packet.append(contentsOf: buf.prefix(n))
        guard packet.count >= 2 else { continue }
        let size = Int(packet[0]) * 256 + Int(packet[1])
        guard size > 60 && size < 1100 else { return false }
        if packet.count < size + 2 { continue }
        do {
            let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: packet.subdata(in: 2..<34))
            let shared = try receiver.sharedSecretFromKeyAgreement(with: sender)
            let key = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: Data(id.utf8),
                sharedInfo: Data("KiteDesk SSH v1".utf8), outputByteCount: 32)
            let sealed = try ChaChaPoly.SealedBox(combined: packet.dropFirst(34))
            var answer = try ChaChaPoly.open(sealed, using: key)
            defer { answer.resetBytes(in: 0..<answer.count) }
            guard answer.count <= 1022, !answer.contains(0), !answer.contains(10), !answer.contains(13),
                getppid() == owner
            else { return false }
            answer.append(10)
            return answer.withUnsafeBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count) == $0.count }
        } catch { return false }
    }
    return false
}

private func promptSSH() -> Int32 {
    let owner = getppid()
    var output = Darwin.stat()
    guard owner > 1, CommandLine.arguments.count == 2, fstat(STDOUT_FILENO, &output) == 0,
        [S_IFIFO, S_IFSOCK].contains(output.st_mode & S_IFMT)
    else { return 1 }

    let prompt = CommandLine.arguments[1]
    guard !prompt.isEmpty, prompt.utf8.count <= 12_000 else { return 1 }
    let safe = String(
        String.UnicodeScalarView(
            prompt.unicodeScalars.filter {
                $0.value == 10
                    || ($0.properties.generalCategory != .control && $0.properties.generalCategory != .format)
            })
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let mode = ProcessInfo.processInfo.environment["SSH_ASKPASS_PROMPT"]
    let hostKey =
        safe.localizedCaseInsensitiveContains("yes/no/fingerprint")
        || (safe.localizedCaseInsensitiveContains("fingerprint") && safe.localizedCaseInsensitiveContains("yes/no"))
    let confirm = hostKey || mode == "confirm" || safe.localizedCaseInsensitiveContains("(yes/no)")
    let notice = mode == "none"
    if mode == nil && !confirm && automaticReply(prompt, owner) { return 0 }
    #if SFTP_TEST
        // Never open any real authentication UI from a fixture process.
        return 2
    #else
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let alert = NSAlert()
        alert.alertStyle = confirm ? .warning : .informational
        alert.messageText =
            notice
            ? "RepublicIDE · SSH 通知" : (hostKey ? "核对 SSH 主机指纹" : (confirm ? "确认 SSH 请求" : "RepublicIDE · SSH 身份验证"))
        let instructions = hostKey ? "请用管理员提供的指纹核对下方信息。确认后，SSH 会记住此主机。\n\n" : ""
        alert.informativeText = instructions + safe
        let secret = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 410, height: 28))
        if notice {
            alert.addButton(withTitle: "关闭")
        } else {
            let accept = alert.addButton(withTitle: hostKey ? "指纹一致，信任主机" : (confirm ? "允许" : "继续"))
            let cancel = alert.addButton(withTitle: "取消")
            cancel.keyEquivalent = "\u{1b}"
            if confirm {
                // First use must be an explicit click. A stray Return must not trust a host.
                accept.keyEquivalent = ""
                alert.window.defaultButtonCell = nil
            } else {
                secret.placeholderString = "输入密码、密钥口令或验证码"
                secret.isAutomaticTextCompletionEnabled = false
                secret.bezelStyle = .roundedBezel
                alert.accessoryView = secret
                alert.window.initialFirstResponder = secret
                accept.keyEquivalent = "\r"
            }
        }
        let timeout = ProcessInfo.processInfo.systemUptime + 170
        let watch = Timer(timeInterval: 0.6, repeats: true) { _ in
            if getppid() != owner || ProcessInfo.processInfo.systemUptime >= timeout {
                NSApplication.shared.abortModal()
            }
        }
        RunLoop.main.add(watch, forMode: .modalPanel)
        defer {
            watch.invalidate()
            secret.stringValue = ""
        }
        app.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, getppid() == owner else { return 1 }
        if notice { return 0 }
        var answer = Data((confirm ? "yes" : secret.stringValue).utf8)
        defer { answer.resetBytes(in: 0..<answer.count) }
        guard answer.count <= 1022, !answer.contains(0), !answer.contains(10), !answer.contains(13) else {
            return 1
        }
        answer.append(10)
        do {
            try FileHandle.standardOutput.write(contentsOf: answer)
            return 0
        } catch { return 1 }
    #endif
}

exit(autoreleasepool { promptSSH() })
