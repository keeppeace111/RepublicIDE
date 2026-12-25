import Foundation
import Darwin
import CryptoKit

private typealias ACPPacket = [String: Any]

/// The session belongs to a single visible chat. A lost ACP session cannot be
/// silently replaced, even if a fresh dsh process has since been started.
final class HarnessConversation: @unchecked Sendable {
    let key = UUID()
    private let lock = NSLock()
    private var reserved = false
    private var binding: String?
    init(persisted: String? = nil) { binding = persisted }
    var persisted: String? { lock.withLock { binding } }
    var hasStarted: Bool { lock.withLock { reserved || binding != nil } }
    fileprivate func bind(_ value: String) { lock.withLock { binding = value } }
    fileprivate func reserve() -> Bool {
        lock.withLock {
            guard !reserved else { return false }
            reserved = true
            return true
        }
    }
}

struct HarnessCatalog {
    var models: [CodexModel] = []
    var selectedModel: String?
    var efforts: [String] = []
    var selectedEffort: String?
    // Send the exact ACP option value back, never a reconstructed route.
    fileprivate var values = [String: String]()

    fileprivate static func parse(_ packet: ACPPacket) throws -> Self {
        guard let settings = packet["configOptions"] as? [ACPPacket],
              let model = settings.first(where: { $0["id"] as? String == "model" }) else {
            throw KitAIFailure("Harness 未提供模型列表，请更新官方客户端。")
        }
        var result = Self()
        let effort = settings.first(where: { $0["id"] as? String == "reasoning_effort" })
        for row in effort?["options"] as? [ACPPacket] ?? [] {
            if let value = KitAIProtocol.modelID(row["value"]), !result.efforts.contains(value) {
                result.efforts.append(value)
            }
        }
        if let current = effort?["currentValue"] as? String, result.efforts.contains(current) {
            result.selectedEffort = current
        }
        let current = model["currentValue"] as? String
        for group in model["options"] as? [ACPPacket] ?? [] {
            for option in group["options"] as? [ACPPacket] ?? [group] {
                guard let value = option["value"] as? String, value.utf8.count < 1024,
                      let pair = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String],
                      pair.count == 2, let name = KitAIProtocol.modelID(pair[1]),
                      ["deepseek-account", "deepseek-official"].contains(pair[0])
                else { continue }
                let id = pair[0] + ":" + name
                guard result.values[id] == nil else { continue }
                result.values[id] = value
                let label = name + (pair[0] == "deepseek-account" ? " · DeepSeek 账号" : " · API Key")
                result.models.append(CodexModel(id: id, name: label, efforts: result.efforts,
                                                 isDefault: current == value, defaultEffort: result.selectedEffort))
                if current == value { result.selectedModel = id }
            }
        }
        guard !result.models.isEmpty else { throw HarnessServer.credentials }
        return result
    }
}

private final class HarnessTurn: KitAIJob {
    let key = UUID()
    let prompt: String, model: String?, effort: String?
    let progress: (String) -> Void
    let complete: (Result<String, Error>) -> Void
    weak var server: HarnessServer?
    var sent = false, buffered = false, clipped = false
    var answer = ""
    private let lock = NSLock()
    private var stopped = false, reported: String?
    var cancelled: Bool { lock.withLock { stopped } }
    var reportedModel: String? { lock.withLock { reported } }
    init(_ server: HarnessServer, _ prompt: String, _ model: String?, _ effort: String?,
         _ progress: @escaping (String) -> Void, _ complete: @escaping (Result<String, Error>) -> Void) {
        self.server = server
        self.prompt = prompt
        self.model = model
        self.effort = effort
        self.progress = progress
        self.complete = complete
    }
    func cancel() {
        lock.withLock { stopped = true }
        server?.cancel(key)
    }
    func finish(_ result: Result<String, Error>, reportedID: String? = nil) {
        lock.withLock { reported = reportedID }
        DispatchQueue.main.async { [self] in if !cancelled { complete(result) } }
    }
}

private final class HarnessRoom {
    let key: UUID
    let chat: HarnessConversation?
    let directoryID: UUID
    let resumeID: String?
    var probe: Bool { chat == nil }
    var id: String?
    var folder: URL?
    var catalog: HarnessCatalog?
    var turn: HarnessTurn?
    var waiters = [(Result<HarnessCatalog, Error>) -> Void]()
    init(_ key: UUID, chat: HarnessConversation?, directoryID: UUID, resumeID: String?) {
        self.key = key
        self.chat = chat
        self.directoryID = directoryID
        self.resumeID = resumeID
    }
    func resolve(_ result: Result<HarnessCatalog, Error>) {
        let callbacks = waiters
        waiters.removeAll()
        for callback in callbacks { callback(result) }
    }
}

/// A local ACP client. No file, terminal or MCP capabilities are advertised.
/// Authentication stays with the installed Harness application.
final class HarnessServer: @unchecked Sendable {
    let executable: URL
    var permission: ((UUID, String, @escaping (Bool) -> Void) -> Void)?
    private let queue = DispatchQueue(label: "RepublicIDE.harness")
    private let writer = DispatchQueue(label: "RepublicIDE.harness.writer")
    private var process: Process?
    private var root: URL?
    private var input: FileHandle?
    private var generation = 0, sequence = 0, idleTicket = 0
    private var ready = false
    private var canResume = false
    private var bytes = Data()
    private var rooms = [UUID: HarnessRoom]()
    private var callbacks = [Int: (Result<ACPPacket, Error>) -> Void]()
    private var decisions = [UUID: (Bool) -> Void]()
    fileprivate static let credentials = KitAIFailure("请在官方 DeepSeek Harness 中登录账号或配置 API Key，并确认模型权限。")
    private static let lost = KitAIFailure("本机 DeepSeek Harness 会话已断开。请检查官方客户端并重启 RepublicIDE 后重试。")
    private static let restoreFailed = KitAIFailure("无法恢复原 DeepSeek Harness 会话。请检查原客户端、登录账号和会话记录。已保留本地历史，未新建会话。")
    init(executable: URL) { self.executable = executable }

    static func locate() -> URL? {
        let cli = "Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/" + cli, home + "/" + cli, "/opt/homebrew/bin/dsh", "/usr/local/bin/dsh", home + "/.local/bin/dsh"]
        return paths.first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    func prepare(conversation: HarnessConversation, completion: @escaping (Result<HarnessCatalog, Error>) -> Void) {
        queue.async {
            self.obtain(conversation) { result in
                let catalog = result.flatMap { room -> Result<HarnessCatalog, Error> in
                    guard let value = room.catalog else { return .failure(Self.lost) }
                    return .success(value)
                }
                DispatchQueue.main.async { completion(catalog) }
            }
        }
    }
    @discardableResult func send(
        prompt: String, model: String?, effort: String?, conversation: HarnessConversation?,
        progress: @escaping (String) -> Void, complete: @escaping (Result<String, Error>) -> Void
    ) -> KitAIJob {
        let job = HarnessTurn(self, prompt, model, effort, progress, complete)
        queue.async {
            guard !job.cancelled else { return }
            self.obtain(conversation) { result in
                do {
                    let room = try result.get()
                    guard !job.cancelled else {
                        if room.probe { self.remove(room, reason: Self.lost) }
                        return
                    }
                    guard room.turn == nil else { throw KitAIFailure("请等待上一次 Harness 请求结束。") }
                    room.turn = job
                    self.configure(room, job, model: true)
                } catch { job.finish(.failure(error)) }
            }
        }
        return job
    }

    // ACP binds the session to its original cwd. Only a UUID is read from the
    // archive to reconstruct that path. Never launch an archived executable.
    private func binding(_ directory: UUID, _ id: String) -> String {
        let reference = "dsh1:\(directory.uuidString):\(id)"
        let scope = [executable.resolvingSymlinksInPath().path,
                     FileManager.default.homeDirectoryForCurrentUser.path, reference].joined(separator: "\0")
        return reference + ":" + Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }
    private static func validID(_ id: String) -> Bool {
        (1...160).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private func obtain(_ conversation: HarnessConversation?,
                        _ completion: @escaping (Result<HarnessRoom, Error>) -> Void) {
        let key = conversation?.key ?? UUID()
        let room: HarnessRoom
        if let existing = rooms[key] {
            room = existing
            if room.catalog != nil { completion(.success(room)); return }
        } else {
            guard conversation?.reserve() != false else { completion(.failure(Self.lost)); return }
            var directory = UUID(), resumeID: String?
            if let previous = conversation?.persisted {
                let parts = previous.split(separator: ":", maxSplits: 3)
                guard parts.count == 4, let saved = UUID(uuidString: String(parts[1])),
                      Self.validID(String(parts[2])), binding(saved, String(parts[2])) == previous,
                      !rooms.values.contains(where: { $0.directoryID == saved || $0.resumeID == String(parts[2]) || $0.id == String(parts[2]) })
                else { completion(.failure(Self.restoreFailed)); return }
                directory = saved
                resumeID = String(parts[2])
            }
            idleTicket += 1
            room = HarnessRoom(key, chat: conversation, directoryID: directory, resumeID: resumeID)
            rooms[key] = room
        }
        room.waiters.append { [weak room] result in
            guard let room else { completion(.failure(Self.lost)); return }
            completion(result.map { _ in room })
        }
        if process == nil { launch() }
        else if ready && room.folder == nil { open(room) }
    }

    private func open(_ room: HarnessRoom) {
        guard let root, rooms[room.key] === room else { return }
        let previous = room.resumeID
        guard previous == nil || canResume else { remove(room, reason: Self.restoreFailed); return }
        let fm = FileManager.default
        let folder = (room.probe ? root : fm.temporaryDirectory)
            .appendingPathComponent("RepublicIDE-ACP-Room-" + room.directoryID.uuidString, isDirectory: true)
        var info = stat()
        guard mkdir(folder.path, 0o700) == 0 || (errno == EEXIST && previous != nil),
              lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o700, (try? fm.contentsOfDirectory(atPath: folder.path).isEmpty) == true
        else { remove(room, reason: KitAIFailure("无法使用独立的 Harness 空目录。")); return }
        room.folder = folder
        var params: ACPPacket = ["cwd": folder.path, "mcpServers": []]
        params["sessionId"] = previous
        request(previous == nil ? "session/new" : "session/resume", params) { result in
            do {
                let response = try result.get()
                // dsh's resume result contains the current config but omits sessionId.
                guard let id = previous ?? response["sessionId"] as? String, Self.validID(id),
                      response["sessionId"] == nil || response["sessionId"] as? String == id else {
                    throw Self.lost
                }
                guard !self.rooms.values.contains(where: { $0 !== room && ($0.id == id || $0.resumeID == id) })
                else { self.stop(); return }
                guard self.rooms[room.key] === room else { self.release(id, folder); return }
                room.id = id
                let catalog = try HarnessCatalog.parse(response)
                if previous == nil { room.chat?.bind(self.binding(room.directoryID, id)) }
                room.catalog = catalog
                room.resolve(.success(catalog))
            } catch { self.remove(room, reason: previous == nil ? error : Self.restoreFailed) }
        }
    }

    private func configure(_ room: HarnessRoom, _ job: HarnessTurn, model: Bool) {
        guard room.turn === job, let catalog = room.catalog, let id = room.id else { return }
        guard !job.cancelled else { finish(room, job, .failure(Self.lost)); return }
        let config = model ? "model" : "reasoning_effort"
        let choice = model ? (job.model ?? catalog.selectedModel) : job.effort
        let current = model ? catalog.selectedModel : catalog.selectedEffort
        if model && choice == nil {
            finish(room, job, .failure(KitAIFailure("请先选择官方 DeepSeek 账号或 API Key 路线的模型。")))
            return
        }
        guard let choice, choice != current else {
            if model { configure(room, job, model: false) } else { submit(room, job) }
            return
        }
        let wireValue = model ? catalog.values[choice] : (catalog.efforts.contains(choice) ? choice : nil)
        guard let value = wireValue else {
            finish(room, job, .failure(KitAIFailure("Harness 未提供所选模型或推理强度，请刷新列表重新选择。")))
            return
        }
        request("session/set_config_option", ["sessionId": id, "configId": config, "value": value]) { result in
            guard room.turn === job else { return }
            do {
                let next = try HarnessCatalog.parse(result.get())
                room.catalog = next
                guard choice == (model ? next.selectedModel : next.selectedEffort) else {
                    throw KitAIFailure("Harness 未确认所选模型或强度，未发送问题。")
                }
                if model { self.configure(room, job, model: false) } else { self.submit(room, job) }
            } catch { self.finish(room, job, .failure(error)) }
        }
    }

    private func submit(_ room: HarnessRoom, _ job: HarnessTurn) {
        guard let id = room.id, let catalog = room.catalog, let chosen = catalog.selectedModel,
              !job.cancelled, chosen == (job.model ?? chosen),
              job.effort == nil || job.effort == catalog.selectedEffort else {
            finish(room, job, .failure(KitAIFailure("Harness 当前选择已变化，未发送问题。")))
            return
        }
        job.sent = true
        let payload: ACPPacket = ["sessionId": id, "prompt": [["type": "text", "text": job.prompt]]]
        request("session/prompt", payload, timeout: 300) { result in
            guard room.turn === job else { return }
            do {
                let response = try result.get()
                let stop = response["stopReason"] as? String
                guard stop == "end_turn" || stop == "max_tokens" else {
                    throw KitAIFailure("Harness 没有完成本轮请求。请检查授权、余额和当前模型。")
                }
                let text = job.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw KitAIFailure("Harness 未返回可显示的答复。") }
                let note = job.clipped || stop == "max_tokens" ? "\n\n［回复已截断］" : ""
                let reported = KitAIProtocol.modelID(response["modelId"] ?? response["model"])
                self.finish(room, job, .success(text + note), reported: reported)
            } catch { self.finish(room, job, .failure(error)) }
        }
    }

    private func finish(_ room: HarnessRoom, _ job: HarnessTurn, _ result: Result<String, Error>, reported: String? = nil) {
        guard room.turn === job else { return }
        room.turn = nil
        job.finish(result, reportedID: reported)
        if room.probe { remove(room, reason: Self.lost) }
    }
    fileprivate func cancel(_ key: UUID) {
        queue.async {
            guard let room = self.rooms.values.first(where: { $0.turn?.key == key }),
                  let job = room.turn, job.sent, let id = room.id else { return }
            self.notify("session/cancel", ["sessionId": id])
            self.queue.asyncAfter(deadline: .now() + 10) { [weak self, weak room, weak job] in
                guard let self, let room, let job, room.turn === job else { return }
                self.remove(room, reason: Self.lost)
            }
        }
    }
    func discard(_ conversation: HarnessConversation) {
        queue.async {
            if let room = self.rooms[conversation.key] { self.remove(room, reason: Self.lost) }
        }
    }
    private func remove(_ room: HarnessRoom, reason: Error) {
        guard rooms.removeValue(forKey: room.key) != nil else { return }
        room.resolve(.failure(reason))
        if let job = room.turn {
            room.turn = nil
            job.finish(.failure(reason))
        }
        if let id = room.id { release(id, room.folder) }
        else if let folder = room.folder { _ = rmdir(folder.path) }
        // Allow the final close to flush. An open chat keeps its original
        // process and session alive indefinitely, even between long turns.
        if rooms.isEmpty && process != nil {
            let ticket = idleTicket
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.idleTicket == ticket, self.rooms.isEmpty, self.process != nil else { return }
                self.stop()
            }
        }
    }
    private func release(_ id: String, _ folder: URL?) {
        request("session/close", ["sessionId": id]) { _ in }
        if let folder { _ = rmdir(folder.path) }
    }

    private func update(_ params: ACPPacket) {
        guard let id = params["sessionId"] as? String, let room = rooms.values.first(where: { $0.id == id }),
              let change = params["update"] as? ACPPacket else { return }
        if change["sessionUpdate"] as? String == "config_option_update" {
            if let next = try? HarnessCatalog.parse(change) { room.catalog = next }
            return
        }
        guard let job = room.turn, job.sent, !job.cancelled, !job.clipped,
              change["sessionUpdate"] as? String == "agent_message_chunk",
              let body = change["content"] as? ACPPacket, body["type"] as? String == "text",
              let text = body["text"] as? String, !text.isEmpty else { return }
        let remaining = max(0, KitAIProtocol.replyLimit - job.answer.utf8.count)
        if text.utf8.count > remaining {
            var prefix = text.utf8.prefix(remaining)
            while !prefix.isEmpty && String(bytes: prefix, encoding: .utf8) == nil { prefix = prefix.dropLast() }
            job.answer += String(decoding: prefix, as: UTF8.self)
            job.clipped = true
        } else { job.answer += text }
        guard !job.buffered else { return }
        job.buffered = true
        queue.asyncAfter(deadline: .now() + 0.04) { [weak room, weak job] in
            guard let room, let job, room.turn === job, !job.cancelled else { return }
            job.buffered = false
            let current = job.answer
            DispatchQueue.main.async { if !job.cancelled { job.progress(current) } }
        }
    }

    private func permissionRequest(_ requestID: Any, _ params: ACPPacket) {
        let tag = generation
        func respond(_ option: String?) {
            guard tag == generation else { return }
            var outcome: ACPPacket = ["outcome": "cancelled"]
            if let option { outcome = ["outcome": "selected", "optionId": option] }
            write(["id": requestID, "result": ["outcome": outcome]])
        }
        guard let sid = params["sessionId"] as? String,
              let room = rooms.values.first(where: { $0.id == sid }), !room.probe,
              let job = room.turn, job.sent, !job.cancelled, decisions.count < 8,
              let call = params["toolCall"] as? ACPPacket, let title = call["title"] as? String, !title.isEmpty,
              let options = params["options"] as? [ACPPacket],
              let option = options.first(where: { $0["kind"] as? String == "allow_once" })?["optionId"] as? String,
              !option.isEmpty, let data = try? JSONSerialization.data(withJSONObject: call, options: .sortedKeys),
              data.count <= 4096 else { respond(nil); return }
        let text = "DeepSeek Harness 请求一次性权限\n" + String(decoding: data, as: UTF8.self)
        let key = UUID()
        decisions[key] = { [weak room, weak job] accept in
            guard let room, let job, room.turn === job, !job.cancelled else { respond(nil); return }
            respond(accept ? option : nil)
        }
        let finish: (Bool) -> Void = { [weak self] value in
            self?.queue.async { [weak self] in self?.decisions.removeValue(forKey: key)?(value) }
        }
        queue.asyncAfter(deadline: .now() + 60) { finish(false) }
        DispatchQueue.main.async { [weak self] in
            guard let handler = self?.permission, !job.cancelled else { finish(false); return }
            handler(room.key, text, finish)
        }
    }

    private func launch() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RepublicIDE-ACP-" + UUID().uuidString)
        let child = Process()
        do {
            let cwd = base.appendingPathComponent("process")
            let fm = FileManager.default
            try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let pipes = (to: Pipe(), from: Pipe())
            child.executableURL = executable
            child.arguments = ["--profile", "acp"]
            child.currentDirectoryURL = cwd
            child.standardInput = pipes.to
            child.standardOutput = pipes.from
            child.standardError = FileHandle.nullDevice
            // Native dsh owns login. No parent API keys, auth sockets, proxies
            // or node/shell startup hooks are forwarded to the subprocess.
            var env = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                       "LANG": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1",
                       "DSH_PERMISSION_MODE": "read-only", "TMPDIR": NSTemporaryDirectory()]
            #if SFTP_TEST
                let testHome = base.appendingPathComponent("home")
                try fm.createDirectory(at: testHome, withIntermediateDirectories: false)
                env["HOME"] = testHome.path
                env["DSH_HOME"] = testHome.appendingPathComponent("dsh").path
            #else
                env["HOME"] = fm.homeDirectoryForCurrentUser.path
                env["USER"] = NSUserName()
            #endif
            child.environment = env
            child.terminationHandler = { _ in try? FileManager.default.removeItem(at: base) }
            try child.run()
            root = base
            process = child
            input = pipes.to.fileHandleForWriting
            _ = fcntl(pipes.to.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let out = pipes.from.fileHandleForReading, tag = generation
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                while true {
                    let chunk = out.availableData
                    self?.receive(chunk, tag)
                    if chunk.isEmpty { break }
                }
            }
            let client = ["name": "republicide", "version": "0.19.1"]
            request("initialize", ["protocolVersion": 1, "clientCapabilities": ACPPacket(), "clientInfo": client]) { result in
                guard case .success(let reply) = result, reply["protocolVersion"] as? Int == 1,
                      let info = reply["agentInfo"] as? ACPPacket, info["name"] as? String == "deepseek-harness-acp"
                else { self.stop(KitAIFailure("无法连接 DeepSeek Harness ACP，请更新官方客户端并重新登录。")); return }
                let capabilities = (reply["agentCapabilities"] as? ACPPacket)?["sessionCapabilities"] as? ACPPacket
                self.canResume = capabilities?["resume"] is ACPPacket
                self.ready = true
                for room in Array(self.rooms.values) { self.open(room) }
            }
        } catch {
            try? FileManager.default.removeItem(at: base)
            stop(KitAIFailure("无法启动本机 DeepSeek Harness，请检查安装及执行权限。"))
        }
    }

    private func notify(_ method: String, _ params: ACPPacket) {
        write(["method": method, "params": params])
    }
    private func request(_ method: String, _ params: ACPPacket, timeout: TimeInterval = 22,
                         _ callback: @escaping (Result<ACPPacket, Error>) -> Void) {
        sequence += 1
        let id = sequence
        callbacks[id] = callback
        write(["id": id, "method": method, "params": params])
        let promptSession = method == "session/prompt" ? params["sessionId"] as? String : nil
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, let done = self.callbacks.removeValue(forKey: id) else { return }
            let failure = KitAIFailure("等待 DeepSeek Harness 响应超时，请检查本机登录和连接。")
            if let sid = promptSession,
               let room = self.rooms.values.first(where: { $0.id == sid }) {
                self.notify("session/cancel", ["sessionId": sid])
                self.remove(room, reason: failure)
            }
            done(.failure(failure))
        }
    }
    private func write(_ packet: ACPPacket) {
        var envelope = packet
        envelope["jsonrpc"] = "2.0"
        guard let input, let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        let tag = generation
        writer.async { [weak self] in
            do { try input.write(contentsOf: data + Data([10])) }
            catch { self?.receive(Data(), tag) }
        }
    }
    private func receive(_ chunk: Data, _ tag: Int) {
        queue.async {
            guard tag == self.generation else { return }
            guard !chunk.isEmpty else { self.stop(); return }
            self.bytes.append(chunk)
            while let end = self.bytes.firstIndex(of: 10) {
                guard end - self.bytes.startIndex <= 4*1024*1024 else { self.stop(); return }
                let line = self.bytes[..<end]
                self.bytes.removeSubrange(...end)
                guard let packet = try? JSONSerialization.jsonObject(with: line) as? ACPPacket,
                      packet["jsonrpc"] as? String == "2.0" else { continue }
                if let method = packet["method"] as? String {
                    let params = packet["params"] as? ACPPacket ?? [:]
                    if let id = packet["id"] {
                        if method == "session/request_permission" { self.permissionRequest(id, params) }
                        else { self.write(["id": id, "error": ["code": -32601, "message": "Unsupported request"]]) }
                    } else if method == "session/update" { self.update(params) }
                } else if let id = packet["id"] as? Int, let callback = self.callbacks.removeValue(forKey: id) {
                    if let result = packet["result"] as? ACPPacket { callback(.success(result)) }
                    else { callback(.failure(Self.credentials)) }
                }
                if tag != self.generation { return }
            }
            if self.bytes.count > 4*1024*1024 { self.stop() }
        }
    }
    func shutdown() { queue.sync { stop() } }
    private func stop(_ reason: Error = HarnessServer.lost) {
        generation += 1
        let child = process
        process = nil; input = nil; root = nil
        ready = false
        bytes = Data()
        callbacks.removeAll()
        decisions.removeAll()
        let existing = rooms.values
        rooms.removeAll()
        for room in existing {
            if let folder = room.folder { _ = rmdir(folder.path) }
            room.resolve(.failure(reason))
            room.turn?.finish(.failure(reason))
            room.turn = nil
        }
        if let child, child.isRunning { child.terminate() }
    }
}
