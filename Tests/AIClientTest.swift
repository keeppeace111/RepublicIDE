import Foundation

@main struct KitAIClientTest {
    static func rejected<T>(_ body: () throws -> T) {
        do {
            _ = try body()
            fatalError("Invalid input was accepted")
        } catch {}
    }

    // Deliver bytes directly to the serial delegate. The dummy task stays
    // suspended for its entire lifetime, including in the cancellation test.
    static func receive(
        _ chunks: [Data], vendor: KitAIVendor = .openAI, status: Int = 200,
        splitBytes: Bool = false, progress expected: [String]? = nil,
        error: Error? = nil, cancel: Bool = false, model: String? = nil
    ) throws -> String {
        let url = URL(string: "https://fixture.invalid/")!
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: url)
        defer { session.invalidateAndCancel() }
        var updates = [String]()
        var outcome: Result<String, Error>?
        let transfer = KitAITransfer(
            vendor: vendor,
            progress: { text in
                precondition(Thread.isMainThread && outcome == nil)
                updates.append(text)
            }
        ) { result in
            precondition(Thread.isMainThread && outcome == nil)
            outcome = result
        }
        func drain() {
            let marker = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { marker.signal() }
            let limit = Date().addingTimeInterval(2)
            while marker.wait(timeout: .now()) != .success {
                precondition(Date() < limit)
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
        }
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        transfer.urlSession(session, dataTask: task, didReceive: response) { precondition($0 == .allow) }
        for chunk in chunks {
            if splitBytes {
                for byte in chunk { transfer.urlSession(session, dataTask: task, didReceive: Data([byte])) }
            } else {
                transfer.urlSession(session, dataTask: task, didReceive: chunk)
            }
            if !cancel { drain() }
            precondition(outcome == nil)
        }
        if let expected { precondition(updates == expected) }
        transfer.urlSession(session, task: task, didCompleteWithError: error)
        if cancel { transfer.cancel() }
        drain()
        if cancel {
            precondition(outcome == nil && updates.isEmpty)
            return ""
        }
        let answer = try outcome!.get()
        let job: KitAIJob = transfer
        precondition(job.reportedModel == model)
        return answer
    }

    static func testStreaming() throws {
        let role =
            "\u{FEFF}: keepalive\r\n\r\ndata: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"reasoning_content\":\"hidden\"}}]}\r\n\r\n"
        let first = "data: {\"choices\":[\r\ndata:{\"delta\":{\"content\":\"你好🙂\"}}]}\r\n\r\n"
        let next = "data:{\"choices\":[{\"delta\":{\"content\":\" 世界\"}}]}\n\n"
        let done = "data: {\"choices\":[],\"usage\":{}}\n\ndata: [DONE]"
        let openAI = [role, first, next, done].map { Data($0.utf8) }
        let reply = try receive(openAI, splitBytes: true, progress: ["你好🙂", "你好🙂 世界"])
        precondition(reply == "你好🙂 世界")
        let together = try receive([Data((first + next + done).utf8)], vendor: .ollama, progress: [reply])
        precondition(together == reply)
        let claude = [
            #"data: {"type":"content_block_start","content_block":{"type":"text","text":"第一段"}}"#,
            #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}"#,
            #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"。"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#,
            #"data: {"type":"message_stop"}"#,
        ].map { Data(($0 + "\r\r").utf8) }
        let anthropic = try receive(claude, vendor: .claude, splitBytes: true, progress: ["第一段", "第一段。"])
        precondition(anthropic.hasPrefix("第一段。") && anthropic.contains("回复已截断"))
        let fallback = Data(" \n{\"choices\":[{\"message\":{\"content\":null,\"refusal\":\"无法回答\"}}]}".utf8)
        let json = try receive([fallback], splitBytes: true, progress: [])
        precondition(json == "无法回答")
        let body = "a" + String(repeating: "测", count: 44 * 1024)
        let long = "data: {\"choices\":[{\"delta\":{\"content\":\"\(body)\"},\"finish_reason\":\"stop\"}]}\n\n"
        let clipped = try receive([Data(long.utf8)])
        precondition(clipped.contains("回复已截断") && !clipped.contains("\u{FFFD}"))
        let partial = Data(first.utf8)
        rejected { try receive([partial]) }
        rejected { try receive([Data("data: {bad json}\n\n".utf8)]) }
        rejected { try receive([Data("data: ".utf8) + Data([0xff, 10, 10])]) }
        rejected { try receive([Data(repeating: 65, count: 4 * 1024 * 1024 + 1)]) }
        rejected { try receive(openAI, status: 401, progress: []) }
        rejected { try receive(openAI, error: URLError(.networkConnectionLost)) }
        let fault = Data("event: error\ndata: {\"error\":{\"message\":\"secret\"}}\n\n".utf8)
        do {
            _ = try receive([partial, fault], vendor: .claude)
            fatalError("Stream error ignored")
        } catch {
            precondition(!error.localizedDescription.contains("secret"))
        }
        _ = try receive(openAI, cancel: true)
        print("PASS: SSE byte boundaries, cumulative progress, JSON fallback, errors, limits and cancellation")
    }

    static func testDeepSeek() throws {
        var cfg = KitAIVendor.deepSeek.preset
        for base in ["https://api.deepseek.com", "https://api.deepseek.com/v1/",
                     "https://api.deepseek.com/chat/completions"] {
            cfg.base = base
            let req = try KitDeepSeekModel.request(cfg, token: "offline")
            precondition(req.httpMethod == "GET" && req.url?.absoluteString == "https://api.deepseek.com/models")
            precondition(req.httpBody == nil && req.value(forHTTPHeaderField: "Authorization") == "Bearer offline")
        }
        for key in ["", "bad token", "bad\nheader"] {
            rejected { try KitDeepSeekModel.request(cfg, token: key) }
        }
        rejected { try KitDeepSeekModel.request(.init(vendor: .openAI, base: cfg.base, model: "test", remember: false), token: "offline") }
        for base in ["https://api.deepseek.com.evil.invalid", "https://api.deepseek.com@fixture.invalid",
                     "http://api.deepseek.com", "https://api.deepseek.com:8080", "https://api.deepseek.com/custom",
                     "https://other.invalid", "http://localhost:8080/v1"] {
            cfg.base = base
            rejected { try KitDeepSeekModel.request(cfg, token: "offline") }
        }
        let list = Data(#"{"data":[{"id":"custom","name":"示例"},{"id":"custom"},{"id":"bad id"},{"id":2},{"id":"deepseek-flash"}]}"#.utf8)
        let decoded = try KitDeepSeekModel.decode(list, status: 200)
        precondition(decoded.count == 2 && decoded[0].name == "示例")
        let visible = KitDeepSeekModel.choices(decoded, current: "manual")
        precondition(visible.map(\.id) == ["custom","deepseek-flash","deepseek-v4-pro","manual"])
        for status in [301, 307, 401, 403, 429, 500] {
            rejected { try KitDeepSeekModel.decode(list, status: status) }
        }
        for bad in ["{}", "{", #"{"data":[]}"#, #"{"data":[{"id":""}]}"#] {
            rejected { try KitDeepSeekModel.decode(Data(bad.utf8), status: 200) }
        }
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://fixture.invalid")!)
        defer { session.invalidateAndCancel() }
        let next = URLRequest(url: URL(string: "https://another.invalid")!)
        let redirect = HTTPURLResponse(url: next.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let job = KitAITransfer(models: { _ in fatalError("unexpected network") })
        job.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: next) {
            precondition($0 == nil)
        }
        print("PASS DeepSeek model list, presets, malformed responses, origin binding and redirect refusal")
    }

    static func main() throws {
        try testDeepSeek()
        let coding = [
            KitAIExchange(prompt: "用 Python 实现区间合并，结果用半开区间。", reply: "def merge(a): pass"),
            KitAIExchange(prompt: "修正，不合并相邻。", reply: "if start < end: pass")
        ]
        for (provider, models) in [(KitAIVendor.deepSeek, ["deepseek-flash","deepseek-v4-pro"]), (.openAI, ["gpt-5.4-mini","gpt-5.4","o3","o4-mini"])] {
            for id in models {
                var config = provider.preset
                config.model = id
                precondition(!config.reasoningLevels.isEmpty)
                for setting in [nil] + config.reasoningLevels.map(Optional.some) {
                    let request = try KitAIProtocol.request(config: config, token: "offline", history: coding,
                        question: "保留这条规则，新增空输入测试", attachment: nil, stream: true, effort: setting)
                    let post = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String:Any]
                    let history = post["messages"] as! [[String:String]]
                    precondition(history.map{$0["role"]!} == ["system","user","assistant","user","assistant","user"])
                    precondition(history[3]["content"] == coding[1].prompt && history[4]["content"] == coding[1].reply)
                    precondition(post["model"] as? String == id)
                    let off = provider == .deepSeek && setting == "none"
                    precondition((post["reasoning_effort"] as? String) == (off ? nil : setting))
                    if provider == .deepSeek && setting != nil {
                        precondition((post["thinking"] as? [String:String])?["type"] == (off ? "disabled":"enabled"))
                    } else { precondition(post["thinking"] == nil) }
                }
                config.base = "https://proxy.invalid/v1"
                precondition(config.reasoningLevels.isEmpty)
                rejected { try KitAIProtocol.request(config: config,token: "offline",history: [],question: "test",attachment:nil,effort:"high") }
            }
        }
        print("PASS official API reasoning controls and context order on multi-round code corrections")
        let domains: [KitAIVendor: String] = [
            .openAI: "platform.openai.com", .claude: "platform.claude.com",
            .gemini: "aistudio.google.com", .deepSeek: "platform.deepseek.com",
            .qwen: "bailian.console.aliyun.com",
        ]
        for provider in KitAIVendor.allCases {
            precondition(provider.accountURL?.host == domains[provider])
            if let url = provider.accountURL {
                precondition(url.scheme == "https" && url.user == nil && url.password == nil)
            }
            var cfg = provider.preset
            if provider == .codex || provider == .harness {
                precondition(cfg.acceptsEmptyKey)
                cfg.base = "https://sample.invalid/"
                rejected {
                    try KitAIProtocol.request(
                        config: cfg, token: "", history: [], question: "test", attachment: nil)
                }
                continue
            }
            if provider == .custom {
                cfg.base = "https://sample.invalid/prefix/v1/"
                cfg.model = "model-123"
            }
            let fake = cfg.acceptsEmptyKey ? "" : "fixture-token"
            let req = try KitAIProtocol.request(
                config: cfg, token: fake,
                history: (0..<15).map { KitAIExchange(prompt: "P\($0)", reply: "A\($0)") },
                question: "检查 Swift", attachment: ("/path/not/sent/例.swift", "print(42)"))
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            let turns = body["messages"] as! [[String: String]]
            precondition(body["stream"] as? Bool == false)
            let streaming = try KitAIProtocol.request(
                config: cfg, token: fake, history: [], question: "测试", attachment: nil, stream: true)
            let streamBody = try JSONSerialization.jsonObject(with: streaming.httpBody!) as! [String: Any]
            precondition(streamBody["stream"] as? Bool == true)
            precondition(streaming.value(forHTTPHeaderField: "Accept")?.contains("text/event-stream") == true)
            precondition(body["model"] as? String == cfg.model)
            let preamble = (body["system"] as? String ?? turns[0]["content"])!
            precondition(preamble.contains(cfg.model) && preamble.contains(cfg.vendor.rawValue))
            precondition(!preamble.contains("fixture-token") && !preamble.contains("仅根据用户提供的文本分析"))
            precondition(body["max_completion_tokens"] == nil && (provider == .claude || body["max_tokens"] == nil))
            precondition(req.httpMethod == "POST")
            precondition(!req.url!.absoluteString.contains("fixture-token"))
            precondition(turns.last?["content"]?.contains("例.swift") == true)
            precondition(turns.last?["content"]?.contains("/path/not/sent") == false)
            precondition(turns.last?["content"]?.contains("print(42)") == true)
            if provider == .claude {
                precondition(req.url!.path == "/v1/messages")
                precondition(req.value(forHTTPHeaderField: "x-api-key") == fake)
                precondition(req.value(forHTTPHeaderField: "Authorization") == nil)
                precondition(body["system"] != nil)
                precondition(turns.count == 31 && turns.first?["content"] == "P0")
                let fixture =
                    #"{"content":[{"type":"thinking","thinking":"skip"},{"type":"text","text":"完成"},{"type":"text","text":"第二段"}]}"#
                let output = try KitAIProtocol.decode(Data(fixture.utf8), status: 200, vendor: provider)
                precondition(output == "完成\n第二段")
            } else {
                precondition(req.url!.path.hasSuffix("/chat/completions"))
                precondition(
                    req.value(forHTTPHeaderField: "Authorization") == (fake.isEmpty ? nil : "Bearer fixture-token"))
                precondition(turns.count == 32 && turns.first?["role"] == "system" && turns[1]["content"] == "P0")
                let fixture = #"{"choices":[{"message":{"content":"已完成"}}]}"#
                let output = try KitAIProtocol.decode(Data(fixture.utf8), status: 200, vendor: provider)
                precondition(output == "已完成")
            }
            let req2 = try KitAIProtocol.request(
                config: cfg, token: fake, history: [], question: "追问", attachment: nil)
            let text2 = String(decoding: req2.httpBody!, as: UTF8.self)
            precondition(!text2.contains("print(42)"))
            print("PASS", provider.rawValue, req.url!.absoluteString)
        }

        var custom = KitAIVendor.custom.preset
        custom.model = "fixture"
        for address in [
            "http://example.org", "http://localhost.other.invalid", "https://key@a.com", "https://a.com/b?k=x",
            "ftp://server", "https://a.com#fragment", " ", "//abc.com",
        ] {
            custom.base = address
            rejected { try custom.endpoint() }
        }
        custom.base = "https://example.invalid/v1/chat/completions/"
        let direct = try custom.endpoint()
        precondition(direct.absoluteString == "https://example.invalid/v1/chat/completions")
        rejected {
            try KitAIProtocol.request(
                config: custom, token: "\r\ninvalid", history: [], question: "test", attachment: nil)
        }
        rejected {
            try KitAIProtocol.request(
                config: custom, token: "", history: [], question: "test",
                attachment: ("big.txt", String(repeating: "x", count: 32769)))
        }
        rejected {
            try KitAIProtocol.request(
                config: custom, token: "", history: [], question: String(repeating: "x", count: 16385),
                attachment: nil)
        }
        rejected { try KitAIProtocol.decode(Data(), status: 401, vendor: .openAI) }
        rejected { try KitAIProtocol.decode(Data(), status: 302, vendor: .openAI) }
        rejected { try KitAIProtocol.decode(Data("{}".utf8), status: 200, vendor: .openAI) }
        let long = [
            KitAIExchange(prompt: "old-long", reply: String(repeating: "a", count: 514 * 1024)),
            KitAIExchange(prompt: "newer", reply: "A"),
        ]
        let bounded = try KitAIProtocol.request(
            config: custom, token: "", history: long, question: "test", attachment: nil)
        let boundedText = String(decoding: bounded.httpBody!, as: UTF8.self)
        precondition(!boundedText.contains("old-long") && boundedText.contains("newer"))
        print("PASS: local protocol fixtures, destination checks, transcript and input limits")
        let forNext = try KitAIProtocol.messages(history: [
            KitAIExchange(prompt: "normal", reply: "A", modelLabel: "old model", reportedModel: "old version"),
            KitAIExchange(prompt: "private", reply: "directory contents", oneTime: true)
        ], question: "next", attachment: nil)
        precondition(forNext.compactMap { $0["content"] } == ["normal", "A", "next"])
        let payload = #"{"model":"snapshot-02","choices":[{"message":{"content":"I am different"}}]}"#
        _ = try receive([Data(payload.utf8)], splitBytes: true, model: "snapshot-02")
        let forged = #"{"choices":[{"message":{"content":"{\"model\":\"forged\"}"}}]}"#
        _ = try receive([Data(forged.utf8)])
        _ = try receive([Data(payload.replacingOccurrences(of: "snapshot-02", with: "bad\\nid").utf8)])
        let part = "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n"
        for meta in [#"{"model":"snapshot-03"}"#, #"{"response":{"model":"snapshot-03"}}"#] {
            let data = "data: " + meta + "\n\n" + part
            _ = try receive([Data(data.utf8)], splitBytes: true, model: "snapshot-03")
        }
        let start = "data: {\"type\":\"message_start\",\"message\":{\"model\":\"opus-x\"}}\n\n"
        let text = "data: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"ok\",\"type\":\"text_delta\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n"
        _ = try receive([Data((start+text).utf8)], vendor: .claude, splitBytes: true, model: "opus-x")
        print("PASS requested and reported IDs, full context, isolated one-time history and forged reply rejection")
        try testStreaming()
    }
}
