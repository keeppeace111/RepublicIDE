import Foundation

/// A dedicated, finite handshake before the node is attached. Nothing from
/// the eventual shell, banners, or SFTP payload is a password request.
final class GatewayAuthentication {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    let token = "KD-" + UUID().uuidString
    private var route: SSHPasswordRoute
    private let destination: String
    private var pending = Data()
    private var requests = 0
    private var total = 0
    private(set) var ready = false
    private(set) var reachedGateway = false
    var timeout: TimeInterval {
        #if SFTP_TEST
            if let testTimeout { return testTimeout }
        #endif
        return reachedGateway ? 35 : 90
    }
    var onStage: ((String) -> Void)?
    var stage = "连接网关"
    var timeoutMessage: String { stage + "超时，请检查该阶段的网络、SSH 服务和登录配置" }
    private func transition(_ label: String) {
        stage = label
        onStage?(label)
    }
    private func nodeError(_ category: Substring) -> Failure {
        let message: String
        switch category {
        case "dns": message = "网关无法解析节点名，请核对节点地址或网关上的 SSH 别名"
        case "timeout": message = "从网关连接节点超时，请检查节点状态和端口"
        case "refused": message = "节点拒绝连接，请核对 SSH 端口及服务状态"
        case "network": message = "网关到节点的网络不可达"
        case "fingerprint": message = "节点指纹验证失败，请联系管理员核对指纹"
        case "authentication": message = "节点认证失败，请核对节点用户名、密码和共用密码设置"
        case "attempts": message = "节点认证次数超限，请检查网关上的密钥选择"
        case "mux": message = "网关的 SSH 连接复用不可用"
        case "ask": message = "网关无法启动 SSH 验证程序"
        default: message = "网关无法登录节点，请核对节点地址和 SSH 配置"
        }
        return Failure(destination + " · " + message)
    }
    private let lock = NSLock()
    private var cancelled = false
    private var promptProcess: Process?

    #if SFTP_TEST
        var testTimeout: TimeInterval?
        var testAsk: ((String, String) -> Data?)?
    #endif

    init(_ profile: SSHProfile) {
        route = SSHPasswordRoute(profile)
        destination = profile.terminalLabel
    }

    func cancel() {
        lock.lock()
        cancelled = true
        if let p = promptProcess, p.isRunning { p.terminate() }
        lock.unlock()
    }

    private func ask(_ text: String, mode: String) throws -> Data? {
        #if SFTP_TEST
            return testAsk?(text, mode)
        #else
            // The bundled helper is only used for manual challenges. It
            // cannot access the outer login's one-time password broker.
            let child = Process()
            let pipe = Pipe()
            child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AskPass")
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = pipe
            child.standardError = FileHandle.nullDevice
            child.arguments = [destination + "\n\n" + text]
            var env = ProcessInfo.processInfo.environment
            env.removeValue(forKey: "KITEDESK_AUTH_PIPE")
            env["SSH_ASKPASS_PROMPT"] = mode == "normal" ? nil : mode
            child.environment = env
            try lock.withLock {
                guard !cancelled else { throw Failure("已取消节点连接") }
                try child.run()
                promptProcess = child
            }
            defer { lock.withLock { promptProcess = nil } }
            var bytes = try pipe.fileHandleForReading.readToEnd() ?? Data()
            child.waitUntilExit()
            guard child.terminationStatus == 0 else { return nil }
            if bytes.last == 10 { bytes.removeLast() }
            return bytes
        #endif
    }

    private func decode(_ hex: Substring) throws -> String {
        let raw = Array(hex.utf8)
        guard raw.count <= 24000, !raw.isEmpty, raw.count.isMultiple(of: 2) else {
            throw Failure("节点认证提示长度异常")
        }
        func digit(_ c: UInt8) throws -> UInt8 {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: throw Failure("节点认证提示编码异常")
            }
        }
        var bytes = [UInt8]()
        for i in stride(from: 0, to: raw.count, by: 2) {
            bytes.append(try digit(raw[i]) * 16 + digit(raw[i + 1]))
        }
        guard !bytes.contains(0) else { throw Failure("节点认证提示无效") }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func respond(_ event: String, send: (Data) throws -> Void) throws {
        let parts = event.split(separator: " ", maxSplits: 2)
        requests += 1
        guard parts.count == 3, parts[0] == "ASK", requests <= 10,
            ["normal", "confirm", "none"].contains(String(parts[1]))
        else { throw Failure("计算节点连接失败，请核对节点、密码或网关的 SSH 环境") }
        transition("验证节点身份")
        let mode = String(parts[1])
        let prompt = try decode(parts[2])
        var answer: Data
        if mode == "normal", let key = route.claim(prompt: prompt, jump: false),
            let saved = SSHPasswords.fetch(key)
        {
            answer = saved
        } else if let manual = try ask(prompt, mode: mode) {
            answer = manual
        } else {
            try send(Data("-\n".utf8))
            throw Failure("已取消节点验证")
        }
        defer { answer.resetBytes(in: 0..<answer.count) }
        guard !lock.withLock({ cancelled }), answer.count <= 1022,
            !answer.contains(0), !answer.contains(10), !answer.contains(13)
        else { throw Failure("已取消节点连接或输入不符合要求") }
        var reply = Data([43])
        defer { reply.resetBytes(in: 0..<reply.count) }
        reply.append(answer)
        reply.append(10)
        try send(reply)
    }

    /// Runs on one connection's I/O queue. Return only ordinary output.
    /// Never consume a byte of application data after the READY line.
    func feed(_ data: Data, send: (Data) throws -> Void) throws -> Data {
        if ready { return data }
        guard !lock.withLock({ cancelled }) else { throw Failure("已取消节点连接") }
        var visible = Data()
        pending.append(data)
        total += data.count
        guard total <= 512 * 1024 else { throw Failure("登录消息过长，已停止连接") }
        let marker = Data((token + " ").utf8)
        while let lf = pending.firstIndex(of: 10) {
            let line = pending[...lf]
            pending.removeSubrange(...lf)
            guard line.starts(with: marker) else {
                if line.contains(where: { $0 != 10 && $0 != 13 }) { visible.append(line) }
                continue
            }
            let event = String(decoding: line.dropFirst(marker.count), as: UTF8.self)
                .trimmingCharacters(in: .newlines)
            if event == "NODE" {
                reachedGateway = true
                transition("网关已连接，正在连接节点")
                continue
            }
            if event == "OPEN" {
                transition("节点已认证，正在打开会话")
                continue
            }
            if event.hasPrefix("ERROR NODE ") { throw nodeError(event.dropFirst(11)) }
            if event == "READY" {
                transition("节点通道已建立")
                ready = true
                visible.append(pending)
                pending.removeAll()
                return visible
            }
            if event.hasPrefix("ERROR 网关") {
                let reason = event.dropFirst(6).prefix(160).filter { $0.isLetter || $0.isWhitespace || $0 == "，" }
                throw Failure(String(reason))
            }
            try respond(event, send: send)
        }
        guard pending.count <= 32768 else { throw Failure("节点登录消息长度异常") }
        return visible
    }
}
