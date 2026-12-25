import AppKit

private final class OfflineCodex: KitAICodexClient {
    class Job: KitAIJob {
        var reportedModel: String?
        var cancelled = false
        func cancel() { cancelled = true }
    }
    var checked: ((CodexStatus) -> Void)?
    var authorized: ((Result<Void, Error>) -> Void)?
    var answered: ((Result<String, Error>) -> Void)?
    var lastJob = Job()
    var prompts: [String] = []
    func status(_ done: @escaping (CodexStatus) -> Void) -> KitAIJob {
        checked = done
        return Job()
    }
    func login(_ done: @escaping (Result<Void, Error>) -> Void) -> KitAIJob {
        authorized = done
        lastJob = Job()
        return lastJob
    }
    func send(
        history: [KitAIExchange], question: String, attachment: (name: String, text: String)?,
        complete: @escaping (Result<String, Error>) -> Void
    ) throws -> KitAIJob {
        precondition(history.count == (prompts.isEmpty ? 0 : 1))  // Aborted and rejected turns never enter history.
        prompts.append(question)
        answered = complete
        lastJob = Job()
        return lastJob
    }
}

@main struct KitAIViewTest {
    @MainActor static func main() throws {
        setbuf(stdout,nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let suite = "app.kitedesk.AI-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KitAIProfiles(defaults: defaults)
        let key = "KiteDesk.AI.selected.v1"
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        defaults.set("Codex", forKey: key)
        let codex = OfflineCodex()
        let view = AssistantPanel(codex: codex, store: store)
        codex.checked!(.signedOut)
        let index = view.indexView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 326, height: 620), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = view
        window.appearance = NSAppearance(named: .darkAqua)
        let second = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 302, height: 220), styleMask: [.borderless], backing: .buffered,
            defer: false)
        second.contentView = index
        second.appearance = window.appearance
        func save(_ width: CGFloat, _ height: CGFloat, _ suffix: String, sidebar: Bool = false) throws {
            let host = sidebar ? second : window
            let target = host.contentView!
            host.setContentSize(NSSize(width: width, height: height))
            target.needsLayout = true
            target.layoutSubtreeIfNeeded()
            guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { fatalError() }
            target.cacheDisplay(in: target.bounds, to: rep)
            let base =
                CommandLine.arguments.count > 1
                ? URL(fileURLWithPath: CommandLine.arguments[1]) : FileManager.default.temporaryDirectory
            try rep.representation(using: .png, properties: [:])!.write(
                to: base.appendingPathComponent(suffix == "codex" ? "codex.png" : "ai-\(suffix).png"))
        }
        try save(826, 506, "codex")
        try save(302, 220, "index", sidebar: true)
        try save(230, 125, "index-small", sidebar: true)
        func all(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { all($0) } }
        func findButton(_ hint: String, in root: NSView? = nil) -> NSButton {
            guard
                let b = all(root ?? index).compactMap({ $0 as? NSButton }).first(where: {
                    $0.toolTip?.contains(hint) == true
                })
            else {
                fatalError("Missing button " + hint)
            }
            return b
        }
        var expanded = 0
        view.onExpand = { expanded += 1 }
        let text = all(view).compactMap({ $0 as? NSTextView }).first!
        for target in [view, index] {
            precondition(target.clipsToBounds)
            let originalSize = target.frame.size
            for size in [NSSize.zero, NSSize(width: 1, height: 1), NSSize(width: 125, height: 86), originalSize] {
                target.setFrameSize(size)
                target.needsLayout = true
                target.layoutSubtreeIfNeeded()
                precondition(all(target).allSatisfy { $0.frame.size.width >= 0 && $0.frame.size.height >= 0 })
            }
        }
        precondition(findButton("打开 Codex 对话").title.contains("未登录"))
        let refresh = findButton("重新检测", in: view)
        let login = findButton("登录 ChatGPT", in: view)
        precondition(login.isEnabled && login.frame.width > 100 && !login.isHiddenOrHasHiddenAncestor)
        refresh.performClick(nil)
        codex.checked!(.missing)
        try save(383, 418, "codex-missing")
        precondition(!findButton("安装说明", in: view).isHiddenOrHasHiddenAncestor)
        refresh.performClick(nil)
        codex.checked!(.signedOut)
        login.performClick(nil)
        let late = codex.authorized!
        findButton("取消登录", in: view).performClick(nil)
        precondition(codex.lastJob.cancelled)
        codex.checked!(.signedOut)
        late(.success(()))
        precondition(findButton("打开 Codex 对话").title.contains("未登录"))
        login.performClick(nil)
        codex.authorized!(.success(()))
        codex.checked!(.signedIn)
        precondition(findButton("打开 Codex 对话").title.contains("已登录"))
        view.previewCatalog(
            CodexCatalog(
                models: [
                    CodexModel(
                        id: "example-small", name: "示例模型 A", efforts: ["low", "high"], isDefault: true,
                        defaultEffort: "low"),
                    CodexModel(
                        id: "example-large", name: "示例模型 B", efforts: ["low", "medium", "high"],
                        defaultEffort: "medium"),
                ],
                limits: [
                    CodexLimit(used: 17, minutes: 300, reset: Date(timeIntervalSince1970: 2_000_000_000)),
                    CodexLimit(used: 48, minutes: 10080, reset: nil),
                ], plan: "离线示例", tokens: 256))
        let choices = view.previewMenu(true)
        precondition(choices.items[2].title == "示例模型 B")
        choices.performActionForItem(at: 2)
        let levelMenu = view.previewMenu(false)
        precondition(levelMenu.items.count == 4 && levelMenu.items[2].title == "中")
        levelMenu.performActionForItem(at: 3)
        precondition(view.previewMenu(false).items[3].state == .on && view.previewMenu(true).items[2].state == .on)
        precondition(view.previewMenu(true).item(withTitle: "查看当前模型信息…") != nil)
        precondition(view.previewMenu(true).item(withTitle: "测试当前模型连接…") != nil)
        precondition(view.previewModelInformation.contains("example-large") && view.previewModelInformation.contains("还没有成功回复"))
        let report = view.previewUsage()
        let labels = all(report).compactMap { ($0 as? NSTextField)?.stringValue }.joined()
        precondition(labels.contains("17%") && labels.contains("48%") && labels.contains("256 tokens"))
        text.string = "不会发送到网页的草稿"
        text.didChangeText()
        findButton("切换到 ChatGPT 官网", in: view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        precondition(
            text.isHiddenOrHasHiddenAncestor && !findButton("在浏览器打开 ChatGPT", in: view).isHiddenOrHasHiddenAncestor)
        let firstWeb = all(view).compactMap { $0 as? ChatGPTView }.first!
        findButton("切换到 ChatGPT 官网", in: view).performClick(nil)
        precondition(all(view).compactMap { $0 as? ChatGPTView }.count == 1)
        findButton("新建对话").performClick(nil)
        precondition(firstWeb.isHidden && all(view).compactMap { $0 as? ChatGPTView }.count == 2)
        findButton("ChatGPT 2").performClick(nil)
        precondition(!firstWeb.isHidden)
        let address = URL(string: "https://chatgpt.com/c/00000000-0000-4000-8000-000000000001")!
        precondition(ChatGPTView.conversationLink(address) == address)
        for invalid in [address.absoluteString+"?q=secret",address.absoluteString+"#secret",
                        "https://chatgpt.com/auth/login","https://chatgpt.com.evil.com/c/0","https://user@chatgpt.com/c/0"] {
            precondition(ChatGPTView.conversationLink(URL(string: invalid)!) == nil)
        }
        precondition(ChatGPTView.official(URL(string:"https://login.auth.openai.com")!))
        precondition(!ChatGPTView.official(URL(string:"https://login.auth.openai.com.evil.com")!))
        precondition(!ChatGPTView.official(URL(string:"https://auth.openai.com:8090")!))
        print("PASS independent ChatGPT views, reuse on reactivation, official-only login and safe conversation links")
        findButton("切换到本机 Codex", in: view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        precondition(!text.isHiddenOrHasHiddenAncestor && text.string == "不会发送到网页的草稿" && codex.prompts.isEmpty)
        text.string = ""
        text.didChangeText()
        expanded = 0
        print("PASS model and effort selection, account usage, web switch and draft isolation")
        try save(326, 620, "normal")
        try save(308, 425, "compact")
        try save(395, 265, "small")
        try save(1000, 500, "large")
        report.wantsLayer = true
        report.layer?.cornerRadius = 15
        report.layer?.borderWidth = 1
        report.layer?.borderColor = NSColor(white: 0.27, alpha: 1).cgColor
        view.addSubview(report)
        report.setFrameOrigin(NSPoint(x: 825, y: 50))
        try save(1132, 570, "usage")
        report.removeFromSuperview()
        text.string = "第一条未提交的草稿"
        text.didChangeText()
        view.isHidden = true
        let other = (defaults.string(forKey: key) == "Claude") ? "OpenAI" : "Claude"
        findButton("新建 " + other + " 对话").performClick(nil)
        precondition(text.string.isEmpty && expanded == 1)
        precondition(findButton("新对话 4").toolTip?.contains(other) == true)
        view.isHidden = false
        text.string = "第二条草稿"
        text.didChangeText()
        findButton("新对话 1").performClick(nil)
        precondition(text.string == "第一条未提交的草稿" && expanded == 2)
        findButton("新对话 4").performClick(nil)
        precondition(text.string == "第二条草稿" && expanded == 3)
        findButton("新建对话").performClick(nil)
        precondition(text.string.isEmpty)
        try save(302, 220, "multi", sidebar: true)
        findButton("打开 Codex 对话").performClick(nil)
        precondition(text.string == "第一条未提交的草稿")
        findButton("发送（回车）", in: view).performClick(nil)
        precondition(codex.prompts == ["第一条未提交的草稿"] && text.string.isEmpty && text.isEditable)
        text.string = "下一轮待编辑"
        text.didChangeText()
        findButton("新对话 4").performClick(nil)
        codex.lastJob.reportedModel = "example-routed"
        codex.answered!(.success("离线测试回复"))
        precondition(text.string == "第二条草稿")
        findButton("打开 Codex 对话").performClick(nil)
        precondition(text.string == "下一轮待编辑")
        view.previewMenu(true).performActionForItem(at: 1)
        precondition(view.previewModelInformation.contains("example-small"))
        precondition(view.previewModelInformation.contains("请求推理强度　high"))
        precondition(view.previewModelInformation.contains("example-large") && view.previewModelInformation.contains("example-routed"))
        precondition(all(view).contains { ($0 as? NSTextField)?.stringValue.contains("示例模型 B  ·  返回 example-routed") == true })
        print("PASS per-turn model name, requested ID and provider reply survive session and model switching")
        text.string = "测试停止"
        text.didChangeText()
        findButton("发送（回车）", in: view).performClick(nil)
        findButton("停止生成", in: view).performClick(nil)
        precondition(codex.lastJob.cancelled && text.string == "测试停止")
        codex.answered!(.success("停止后到达的回复"))
        precondition(text.string == "测试停止")
        findButton("发送（回车）", in: view).performClick(nil)
        precondition(text.isEditable && text.string.isEmpty)
        text.string = "草稿二"
        text.didChangeText()
        findButton("停止生成", in: view).performClick(nil)
        precondition(text.string == "草稿二" && codex.lastJob.cancelled)
        findButton("发送（回车）", in: view).performClick(nil)
        text.string = "草稿三"
        text.didChangeText()
        codex.answered!(.failure(KitAIFailure("离线请求失败")))
        precondition(text.string == "草稿三")
        findButton("发送（回车）", in: view).performClick(nil)
        precondition(text.string.isEmpty)
        codex.answered!(.failure(KitAIFailure("离线请求失败")))
        precondition(text.string == "草稿三")
        print("PASS clear on send, editable independent draft across chat switching, stop, failure and late callbacks")
        refresh.performClick(nil)
        codex.checked!(.signedOut)
        login.performClick(nil)
        view.shutdown()
        precondition(codex.lastJob.cancelled)
        print("PASS offline ChatGPT login, cancellation, missing CLI, account re-check and Codex chat")
        print("PASS AI panel, detached session list, cross-vendor draft isolation and independent expansion")
        let settings = KitAISettings(store, selected: .codex, loadToken: false)
        let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: 434, height: 288))
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        window.contentView = backdrop
        backdrop.addSubview(settings)
        settings.setFrameOrigin(NSPoint(x: 16, y: 16))
        for vendor in KitAIVendor.allCases {
            settings.provider.selectItem(withTitle: vendor.rawValue)
            settings.provider.sendAction(settings.provider.action, to: settings.provider.target)
            let buttons = all(settings).compactMap { $0 as? NSButton }
            let login = buttons.filter { !$0.isHiddenOrHasHiddenAncestor && $0.title.hasPrefix("登录 ") }
            precondition(settings.address.isHidden == (vendor == .codex || vendor == .harness))
            precondition(settings.key.isHidden == (vendor == .codex || vendor == .harness))
            if let url = vendor.accountURL {
                precondition(login.count == 1 && login[0].title.contains(vendor.rawValue))
                precondition(login[0].toolTip?.contains(url.host!) == true)
            } else {
                precondition(login.isEmpty)
            }
            if vendor == .codex || vendor == .harness || vendor == .openAI {
                try save(434, 288, "settings-" + vendor.rawValue)
            }
        }
        print("PASS provider-specific account links and Codex settings without API fields")
        var pending = [(URLRequest,KitAITransfer)]()
        KitAITransfer.testTransport = { pending.append(($0, $1)) }
        defer { KitAITransfer.testTransport = nil }
        func respond(_ payload: String, status: Int = 200) {
            let (request, transfer) = pending.removeFirst()
            let session = URLSession(configuration: .ephemeral)
            let task = session.dataTask(with: request)
            defer { session.invalidateAndCancel() }
            let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            transfer.urlSession(session, dataTask: task, didReceive: reply) { precondition($0 == .allow) }
            transfer.urlSession(session, dataTask: task, didReceive: Data(payload.utf8))
            transfer.urlSession(session, task: task, didCompleteWithError: nil)
            let marker = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { marker.signal() }
            let limit = Date().addingTimeInterval(2)
            while marker.wait(timeout: .now()) != .success {
                precondition(Date() < limit)
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
        }
        settings.provider.selectItem(withTitle: "DeepSeek")
        settings.provider.sendAction(settings.provider.action, to: settings.provider.target)
        let selector = settings.deepSeekModel
        precondition(selector.isEditable && !selector.isHidden && settings.model.isHidden)
        precondition(selector.objectValues as? [String] == ["deepseek-flash","deepseek-v4-pro"])
        selector.selectItem(at: 1)
        precondition(settings.candidate.model == "deepseek-v4-pro")
        selector.stringValue = "manual-id"
        precondition(settings.candidate.model == "manual-id")
        let reload = findButton("刷新 DeepSeek 模型列表", in: settings)
        settings.key.stringValue = "fixture"
        reload.performClick(nil)
        precondition(pending.count == 1 && pending[0].0.httpMethod == "GET")
        respond(#"{"data":[{"id":"fixture-model","name":"New"}]}"#)
        precondition(settings.candidate.model == "manual-id" && selector.objectValues.first as? String == "fixture-model")
        try save(434, 288, "settings-DeepSeek")
        reload.performClick(nil)
        settings.address.stringValue = "https://other.invalid"
        settings.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: settings.address))
        respond(#"{"data":[{"id":"stale-model"}]}"#)
        precondition(settings.secret.isEmpty && settings.available.isEmpty)
        print("PASS DeepSeek editable settings picker, refresh, manual fallback and stale response after endpoint change")

        try store.save(KitAIVendor.deepSeek.preset, key: "fixture")
        let panel = AssistantPanel(codex: OfflineCodex(), store: store)
        window.contentView = panel
        let draft = all(panel).compactMap({ $0 as? NSTextView }).first!
        let send = findButton("发送（回车）", in: panel)
        let levels = panel.previewMenu(false)
        precondition(levels.items[0].title == "服务默认" && levels.items[0].state == .on)
        levels.performActionForItem(at: levels.indexOfItem(withTitle: "最高"))
        precondition(panel.previewModelInformation.contains("请求推理强度　max"))
        draft.string = "第一问"
        draft.didChangeText()
        send.performClick(nil)
        precondition(pending.count == 1 && pending[0].0.httpMethod == "POST")
        precondition(draft.string.isEmpty && draft.isEditable)
        let deep = try JSONSerialization.jsonObject(with: pending[0].0.httpBody!) as! [String:Any]
        precondition(deep["reasoning_effort"] as? String == "max")
        precondition((deep["thinking"] as? [String:String])?["type"] == "enabled")
        draft.string = "等待时修改草稿"
        draft.didChangeText()
        draft.setSelectedRange(NSRange(location: 2, length: 1))
        respond(#"{"model":"deepseek-actual","choices":[{"message":{"content":"第一答"}}]}"#)
        precondition(panel.previewModelInformation.contains("deepseek-actual（与请求不同）"))
        precondition(draft.string == "等待时修改草稿" && draft.selectedRange().location == 2)
        print("PASS asynchronous API success leaves next draft and cursor untouched")
        draft.string = "第二问"
        draft.didChangeText()
        let menu = panel.previewMenu(true)
        precondition(menu.items[0].state == .on && menu.items[1].title == "deepseek-v4-pro")
        menu.performActionForItem(at: 1)
        precondition(draft.string == "第二问" && panel.previewMenu(true).items[1].state == .on)
        precondition(store.profile(.deepSeek).model == "deepseek-v4-pro")
        send.performClick(nil)
        let post = try JSONSerialization.jsonObject(with: pending[0].0.httpBody!) as! [String:Any]
        precondition(post["model"] as? String == "deepseek-v4-pro" && post["reasoning_effort"] as? String == "max")
        let messages = post["messages"] as! [[String:String]]
        precondition(messages.suffix(3).compactMap { $0["content"] } == ["第一问","第一答","第二问"])
        respond(#"{"choices":[{"message":{"content":"第二答"}}]}"#)
        let options = panel.previewMenu(true)
        options.performActionForItem(at: options.indexOfItem(withTitle: "刷新 DeepSeek 模型"))
        precondition(pending.count == 1 && pending[0].0.httpMethod == "GET")
        respond(#"{"data":[{"id":"remote-model","name":"远程模型"}]}"#)
        let dynamic = panel.previewMenu(true)
        precondition(dynamic.items[0].title.contains("remote-model") && dynamic.items[2].state == .on)
        dynamic.performActionForItem(at: 0)
        precondition(store.profile(.deepSeek).model == "remote-model")
        precondition(panel.previewModelInformation.contains("服务未提供模型 ID"))
        let directory = #"{"entries":[{"name":"private.tsv","type":"file","sizeBytes":35}],"truncated":false}"#
        var accept = false
        var reads = 0
        panel.onRemoteDirectory = { done in reads += 1; done(.success(directory)) }
        panel.confirmDirectoryFixture = { recipient, text in
            precondition(recipient.contains("DeepSeek") && recipient.contains("remote-model") && text == directory)
            return accept
        }
        precondition(reads == 0)
        panel.previewAttachDirectory()
        precondition(reads == 1 && panel.previewAttachment == nil)
        accept = true
        panel.previewAttachDirectory()
        precondition(panel.previewAttachment == directory)
        panel.previewMenu(true).performActionForItem(at: 1)
        precondition(panel.previewAttachment == nil)
        panel.previewMenu(true).performActionForItem(at: 0)
        panel.previewAttachDirectory()
        draft.string = "目录分析问题"
        draft.didChangeText()
        let history = panel.previewModelInformation
        var probeResult = ""
        var challengePrompt = ""
        func begin() throws -> String {
            probeResult = ""
            panel.previewModelTest { probeResult = $0 + "\n" + $1 }
            precondition(pending.count == 1)
            let body = try JSONSerialization.jsonObject(with: pending[0].0.httpBody!) as! [String:Any]
            let lines = body["messages"] as! [[String:String]]
            precondition(body["model"] as? String == "remote-model" && lines.count == 2)
            precondition(body["thinking"] == nil && body["reasoning_effort"] == nil)
            precondition(!lines.description.contains("private.tsv") && !lines.description.contains("目录分析问题"))
            challengePrompt = lines.last!["content"]!
            let parts = challengePrompt.split(separator: "\n")
            let marker = String(parts.last!)
            precondition(marker.hasPrefix("RI-") && marker.count == 23)
            let terms = parts[1].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            precondition(terms.count == 3 && terms.allSatisfy { (10...99).contains($0) })
            let value = String(terms[0] * terms[1] + terms[2])
            precondition(!challengePrompt.contains(value))
            return marker + ":" + value
        }
        func answer(_ token: String, _ id: String?) throws {
            var body: [String:Any] = ["choices":[["message":["content":token]]]]
            body["model"] = id
            respond(String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
        }
        let marker = try begin()
        try answer(marker, "remote-model")
        precondition(probeResult.contains("校验结果与模型 ID 均匹配") && probeResult.contains(marker))
        let secondMarker = try begin()
        precondition(secondMarker.split(separator: ":").first != marker.split(separator: ":").first)
        try answer(secondMarker, "different-model")
        precondition(probeResult.contains("与请求不同") && probeResult.contains("different-model"))
        try answer(try begin(), nil)
        precondition(probeResult.contains("未提供模型 ID"))
        _ = try begin()
        try answer(challengePrompt, "remote-model")
        precondition(probeResult.contains("未完全匹配") && probeResult.contains("预期回复") && probeResult.contains("实际回复"))
        try answer("extra" + (try begin()), "remote-model")
        precondition(probeResult.contains("未完全匹配"))
        _ = try begin()
        respond("{}", status: 401)
        precondition(probeResult.contains("测试失败") && probeResult.contains("401"))
        let lateMarker = try begin()
        let running = panel.previewMenu(true)
        running.performActionForItem(at: running.indexOfItem(withTitle: "取消模型连接测试"))
        try answer(lateMarker, "remote-model")
        precondition(probeResult.isEmpty && panel.previewModelInformation == history)
        precondition(panel.previewAttachment == directory && draft.string == "目录分析问题")
        print("PASS isolated arithmetic challenge, rejected echo, fresh nonce, mismatched route, missing model, unexpected text, API failure and cancellation")

        send.performClick(nil)
        let request = try JSONSerialization.jsonObject(with: pending[0].0.httpBody!) as! [String:Any]
        let payload = (request["messages"] as! [[String:String]]).last!["content"]!
        let file = try JSONSerialization.jsonObject(with: Data(payload.components(separatedBy: "\n").last!.utf8)) as! [String:String]
        precondition(file["content"] == directory && panel.previewAttachment == nil)
        respond(#"{"model":"remote-model","choices":[{"message":{"content":"已分析"}}]}"#)
        draft.string = "下一轮"
        draft.didChangeText()
        send.performClick(nil)
        let next = String(decoding: pending[0].0.httpBody!, as: UTF8.self)
        precondition(!next.contains("private.tsv") && !next.contains("已分析") && !next.contains("目录分析问题"))
        respond(#"{"choices":[{"message":{"content":"完成"}}]}"#)
        panel.previewAttachDirectory()
        findButton("新建对话", in: panel.indexView).performClick(nil)
        precondition(panel.previewAttachment == nil)
        print("PASS explicit directory consent, exact approved list, one request only, isolation across models/chats and no list in history")
        precondition(panel.previewMenu(true).items[0].state == .on && draft.string.isEmpty)

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let binary = temp.appendingPathComponent("dsh")
        let script = #"""
        #!/usr/bin/python3 -I
        import sys,json
        assert sys.argv[1:]==['--profile','acp']
        sessions={}
        def emit(**kw): print(json.dumps(dict(jsonrpc="2.0",**kw)),flush=True)
        def cfg(row):
            model=json.dumps(['deepseek-official','deepseek-v4-flash'])
            return [dict(id="model",currentValue=model,options=[dict(value=model)]),
                    dict(id="reasoning_effort",currentValue=row['effort'],options=[dict(value=v) for v in ('low','high','max')])]
        for line in sys.stdin:
            q=json.loads(line);p=q['params'];m=q['method'];result={}
            if m=='initialize':
                result=dict(protocolVersion=1,agentInfo=dict(name="deepseek-harness-acp"))
            elif m=='session/new':
                sid=str(len(sessions)+1);sessions[sid]=row=dict(count=0,effort='high')
                result=dict(sessionId=sid,configOptions=cfg(row))
            else:
                sid=p['sessionId'];row=sessions[sid]
                if m=='session/set_config_option':
                    assert p['configId']=='reasoning_effort'
                    row['effort']=p['value'];result=dict(configOptions=cfg(row))
                elif m=='session/prompt':
                    row['count']+=1
                    assert len(p['prompt'])==1 and p['prompt'][0]['text']=='visit-'+sid+'-'+str(row['count'])
                    assert row['effort']==('max' if sid=='1' else 'high')
                    u=dict(sessionUpdate='agent_message_chunk',content=dict(type='text',text='fixture-ok'))
                    emit(method='session/update',params=dict(sessionId=sid,update=u))
                    result=dict(stopReason='end_turn')
                else: assert m=='session/close'
            emit(id=q['id'],result=result)
        """#
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        panel.harnessFixture = binary
        let launcher = panel.previewMenu(true)
        launcher.performActionForItem(at: launcher.indexOfItem(withTitle: "使用本机 DeepSeek Harness"))
        func waitFor(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(12)
            while !condition() {
                precondition(Date() < deadline, panel.previewModelInformation)
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        waitFor { panel.previewModelInformation.contains("deepseek-official:deepseek-v4-flash") }
        let menuH = panel.previewMenu(false)
        menuH.performActionForItem(at: menuH.indexOfItem(withTitle: "最高"))
        precondition(panel.previewModelInformation.contains("请求推理强度　max"))
        func visit(_ row: Int, _ turn: Int) {
            draft.string = "visit-\(row)-\(turn)"
            draft.didChangeText()
            send.performClick(nil)
            precondition(draft.string.isEmpty && draft.isEditable)
            draft.string = "草稿 \(row)"
            draft.didChangeText()
            waitFor { panel.harnessTestReplies.count == turn }
            precondition(panel.harnessTestReplies.last == "fixture-ok")
            precondition(draft.string == "草稿 \(row)" && pending.isEmpty)
        }
        visit(1,1)
        visit(1,2)
        findButton("新建对话", in: panel.indexView).performClick(nil)
        waitFor { panel.previewModelInformation.contains("请求推理强度　high") }
        precondition(panel.harnessTestReplies.isEmpty && draft.string.isEmpty)
        visit(2,1)
        findButton("visit-1-1", in: panel.indexView).performClick(nil)
        precondition(draft.string == "草稿 1" && panel.harnessTestReplies.count == 2)
        visit(1,3)
        try save(738, 468, "harness")
        try save(318, 488, "harness-compact")
        print("PASS Harness menu, native session A/A/B/A, independent effort and drafts, no API fallback or history replay")
        panel.shutdown()
        var otherSite = KitAIVendor.deepSeek.preset
        otherSite.base = "https://other.invalid"
        _ = try store.selectDeepSeekModel("another", for: otherSite)
        let otherToken = try store.token(for: otherSite)
        precondition(store.profile(.deepSeek).model == "remote-model" && otherToken.isEmpty)
        print("PASS DeepSeek toolbar selection, actual next request, retained history and draft, refreshed model and new-chat default")

        let home = temp.appendingPathComponent("AI 记录")
        let sentinel = "TEST-PRIVATE-TOKEN-492757"
        let profile = KitAIVendor.deepSeek.preset
        try store.save(profile, key: sentinel)
        func launch() -> AssistantPanel {
            let p = AssistantPanel(codex: OfflineCodex(), store: store, historyDirectory: home)
            window.contentView = p
            second.contentView = p.indexView
            return p
        }
        func write(_ p: AssistantPanel, _ message: String, send: Bool = false) {
            p.testPrompt.string = message
            p.testPrompt.didChangeText()
            if send { findButton("发送（回车）", in: p).performClick(nil) }
        }
        let a = launch()
        precondition((try? ChatHistory(home)) == nil)
        write(a, "之前的提问", send: true)
        respond(#"{"model":"model-01","choices":[{"message":{"content":"之前的回答"}}]}"#)
        write(a,"第一条草稿")
        a.testNew()
        write(a,"下一条草稿")
        a.shutdown()
        let b = launch()
        precondition(b.testHistory.map(\.number) == [2,1] && b.testCurrent.number == 2)
        precondition(b.testPrompt.string == "下一条草稿" && pending.isEmpty)
        b.testActivate(1)
        precondition(b.testPrompt.string == "第一条草稿" && b.harnessTestReplies == ["之前的回答"])
        let binding = b.testCurrent.apiIdentity
        precondition(binding != nil && (try? ChatIdentity.binding(profile,key:"different",previous:binding)) == nil)
        write(b,"重启续聊",send:true)
        let sentAfterRestart = String(decoding: pending[0].0.httpBody!, as: UTF8.self)
        precondition(sentAfterRestart.contains("之前的提问") && sentAfterRestart.contains("之前的回答"))
        precondition(!sentAfterRestart.contains("草稿"))
        write(b, "新草稿保留")
        b.shutdown()
        respond(#"{"choices":[{"message":{"content":"不应覆盖草稿"}}]}"#)
        let c = launch()
        precondition(c.testCurrent.number == 1 && c.testPrompt.string == "新草稿保留" && pending.isEmpty)
        precondition(c.testCurrent.total == 2 && c.testCurrent.pending == nil)
        write(c,"继续对话",send:true)
        let resumed = String(decoding: pending[0].0.httpBody!, as: UTF8.self)
        precondition(resumed.contains("之前的回答") && !resumed.contains("重启续聊"))
        respond(#"{"choices":[{"message":{"content":"续聊成功"}}]}"#)
        for i in 1...280 { c.testAppend(KitAIExchange(prompt: "q\(i)",reply: "a\(i)")) }
        c.testRemove(false)
        precondition(c.testCurrent.number == 2)
        c.shutdown()
        let disk = try ChatHistory(home)
        let archived = try disk.archived()
        let head = try disk.page(1,through:3)
        precondition(archived.map(\.0) == [1] && head[0].exchange.reply == "之前的回答")
        precondition(head[1].exchange.oneTime && head[2].exchange.reply == "续聊成功")
        disk.close()
        let bytes = try Data(contentsOf: home.appendingPathComponent("chats.sqlite3"))
        precondition(bytes.range(of: Data(sentinel.utf8)) == nil)
        let d = launch()
        d.testRestore(1)
        precondition(d.testCurrent.total == 283 && d.harnessTestReplies.count == KitAIProtocol.maxExchanges)
        precondition(d.harnessTestReplies.last == "a280")
        d.testRemove(true)
        d.shutdown()
        let check = try ChatHistory(home)
        let removed = try check.load(1)
        let rest = try check.load()
        precondition(removed.isEmpty && rest.count == 1 && rest[0].state.draft == "下一条草稿")
        precondition((try? check.page(1,through:1)) == nil)
        check.close()
        let stacked = launch()
        for i in 0..<14 {
            write(stacked,"分组草稿\(i)")
            stacked.testNew()
        }
        precondition(stacked.testHistory.count == 12)
        stacked.shutdown()
        let verify = try ChatHistory(home)
        let overflow = try verify.archived()
        precondition(overflow.count == 3)
        verify.close()
        let linkTest = ChatGPTView()
        linkTest.restoreLink(address.absoluteString)
        precondition(linkTest.savedLink == address.absoluteString)
        let unsafeLink = ChatGPTView()
        unsafeLink.restoreLink("https://bad.invalid/c/\(UUID().uuidString)")
        precondition(unsafeLink.savedLink == nil)
        let broken = temp.appendingPathComponent("corrupt")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        let brokenFile = broken.appendingPathComponent("chats.sqlite3")
        try Data("bad-storage".utf8).write(to: brokenFile)
        precondition((try? ChatHistory(broken)) == nil)
        let unchanged = try Data(contentsOf: brokenFile)
        precondition(unchanged == Data("bad-storage".utf8))
        print("PASS durable panel relaunch, interrupted turn, API continuity, independent drafts, identity, lock, archive, 283 turns, deletion, overflow, safe link and corruption guard")
        // In-memory Agent permission is bound to this row, job and filesystem
        // identity. Never save the grant or let it follow a probed/new session.
        let agentHome = temp.appendingPathComponent("agent-history")
        let folder = temp.appendingPathComponent("项目 A", isDirectory: true)
        let otherFolder = temp.appendingPathComponent("项目 B", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        store.select(.codex)
        let driver = OfflineCodex()
        let enabled = AssistantPanel(codex: driver, store: store, historyDirectory: agentHome)
        driver.checked!(.signedIn)
        window.contentView = enabled
        second.contentView = enabled.indexView
        let enableAgent = findButton("开启 Agent", in: enabled)
        precondition(!enableAgent.isHidden && enableAgent.isEnabled)
        precondition(enabled.previewMenu(true).item(withTitle: "开启 Agent…") != nil)
        enabled.testChooseWorkspace = { nil }
        enableAgent.performClick(nil)
        precondition(enabled.agentPathForTest == nil)
        enabled.testChooseWorkspace = { folder }
        write(enabled, "草稿保持不变")
        enableAgent.performClick(nil)
        let real = folder.resolvingSymlinksInPath()
        precondition(enabled.agentPathForTest?.path == real.path)
        let info = enabled.previewModelInformation
        for term in [real.path,"网络访问　开启","命令执行　开启","工作区可读写","按需申请"] {
            precondition(info.contains(term))
        }
        try save(750, 485, "agent")
        try save(305, 370, "agent-compact")
        let sample = OfflineCodex.Job()
        var seen = 0
        enabled.testApprovalDecision = { title, body in
            seen += 1
            precondition(title.contains("命令") && body == "pwd")
            return false
        }
        precondition(!enabled.requestForTest(sample, at: otherFolder))
        precondition(!enabled.requestForTest(sample, at: real, sameChat: false))
        precondition(seen == 0)
        precondition(!enabled.requestForTest(sample, at: real) && seen == 1)
        enabled.testApprovalDecision = { _,_ in true }
        precondition(enabled.requestForTest(sample, at: real))
        enabled.testApprovalDecision = { _,_ in enabled.testNew(); return true }
        precondition(!enabled.requestForTest(sample, at: real))
        enabled.testApprovalDecision = nil
        precondition(enabled.agentPathForTest == nil)
        enabled.testActivate(1)
        precondition(enabled.testPrompt.string == "草稿保持不变" && enabled.agentPathForTest?.path == real.path)
        let moved = temp.appendingPathComponent("原文件夹", isDirectory:true)
        try FileManager.default.moveItem(at:folder,to:moved)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        enabled.testApprovalDecision = { _,_ in fatalError("Folder was replaced") }
        precondition(!enabled.requestForTest(sample, at: real))
        enabled.stopAgentForTest()
        precondition(enabled.agentPathForTest == nil)
        enableAgent.performClick(nil)
        precondition(enabled.agentPathForTest != nil)
        enabled.shutdown()
        let restarted = AssistantPanel(codex: OfflineCodex(), store: store, historyDirectory: agentHome)
        precondition(restarted.testPrompt.string == "草稿保持不变" && restarted.agentPathForTest == nil)
        restarted.shutdown()
        print("PASS Codex Agent picker, four capabilities, separate chats, approval and rejection, changed target, replacement, revoke and safe restart")
    }
}
