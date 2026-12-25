import AppKit

protocol KitAICodexClient: AnyObject {
    func status(_ done: @escaping (CodexStatus) -> Void) -> KitAIJob
    func login(_ done: @escaping (Result<Void, Error>) -> Void) -> KitAIJob
    func send(
        history: [KitAIExchange], question: String, attachment: (name: String, text: String)?,
        complete: @escaping (Result<String, Error>) -> Void
    ) throws -> KitAIJob
}
extension LocalCodex: KitAICodexClient {}

private enum CodexSetup {
    static let key = "KiteDesk.Codex.executable"
    static var path: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func instructions() {
        NSWorkspace.shared.open(URL(string: "https://developers.openai.com/codex/cli/")!)
    }
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择本机的 Codex 命令行程序"
        panel.message = "请选择你信任的 codex 可执行文件。可按 ⇧⌘G 输入路径。"
        panel.prompt = "选择"
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        guard LocalCodex(path: file.path).executable != nil else {
            let alert = NSAlert()
            alert.messageText = "请选择名为 codex 的可执行文件。"
            styleDialog(alert)
            alert.runModal()
            return nil
        }
        return file.path
    }
}

private enum HarnessSetup {
    static let key = "KiteDesk.Harness.executable"
    static var path: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func resolve(_ path: String) -> URL? {
        if path.isEmpty { return HarnessServer.locate() }
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), url.lastPathComponent == "dsh",
              FileManager.default.isExecutableFile(atPath: path),
              (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return nil }
        return url
    }
    static func instructions() {
        NSWorkspace.shared.open(URL(string: "https://github.com/deepseek-ai/deepseek-harness")!)
    }
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择 DeepSeek Harness"
        panel.message = "选择官方 DeepSeek Harness.app 或可信的 dsh 命令行程序。"
        panel.prompt = "选择"
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        let path = file.pathExtension == "app" ? file.appendingPathComponent("Contents/Resources/runtime/cli/bin/dsh").path : file.path
        guard resolve(path) != nil else {
            let alert = NSAlert()
            alert.messageText = "没有找到可执行的 dsh，请确认程序版本和位置。"
            styleDialog(alert)
            alert.runModal()
            return nil
        }
        return path
    }
}

private enum KitAIStyle {
    static let bg = DeskTheme.color(0x212121, 0xFFFFFF)
    static let field = DeskTheme.color(0x303030, 0xF1F3F6)
    static let line = DeskTheme.color(0x363636, 0xE0E4EA)
    static let fg = DeskTheme.color(0xEEEEEE, 0x222631)
    static let muted = DeskTheme.color(0xAAAAAA, 0x5D6575)
    static let blue = DeskTheme.color(0x659AF5, 0x2563AF)
    static let pale = DeskTheme.color(0xA1BEEA, 0x2F5B97)
    static let textBlue = DeskTheme.color(0x83AEF7, 0x255CA9)
    static let accentFill = DeskTheme.color(0x303E56, 0xE4F0FF)
    static let softFill = DeskTheme.color(0x30333A, 0xEFF2F6)
    static let failure = DeskTheme.color(0xF39985, 0xA13430)
    static let code = DeskTheme.color(0xA2C9AA, 0x296B47)
    static let success = DeskTheme.color(0x7DC7A0, 0x176644)
    static let pending = DeskTheme.color(0xD3B681, 0x865216)
    static let primaryHover = DeskTheme.color(0xFFFFFF, 0x10141D)
    static let selected = DeskTheme.color(0x2C3B53, 0xDFEBFF)
    static let selectedHover = DeskTheme.color(0x334765, 0xD1E3FF)
    static let selectedTitle = DeskTheme.color(0xE0E9F9, 0x163158)
    static let selectedDetail = DeskTheme.color(0xB0C3DE, 0x3E5C87)
    static let softHover = DeskTheme.color(0x3A3F48, 0xE1E6EF)
    static let switcher = DeskTheme.color(0x2B2B2B, 0xEFF1F4)
    static let outline = DeskTheme.color(0x454545, 0xDDE1E7)
    static let document = DeskTheme.color(0x8EC4D8, 0x32657E)
    static let analysis = DeskTheme.color(0x93CBA4, 0x267048)
    static let idea = DeskTheme.color(0xC9ACE6, 0x724AA1)
    static let inputEdge = DeskTheme.color(0x414550, 0xCFD6E2)
    static let focusEdge = DeskTheme.color(0x565656, 0x809AC4)
    static let idleEdge = DeskTheme.color(0x393939, 0xD1D7DF)
    static let disabled = DeskTheme.color(0x575757, 0xB7BEC9)
    static let switchActive = DeskTheme.color(0x424242, 0xFFFFFF)
    static let switchHover = DeskTheme.color(0x3C3C3C, 0xE0E5ED)
    static let usagePanel = DeskTheme.color(0x272727, 0xF9FAFB)
    static let usageTrack = DeskTheme.color(0x464646, 0xDADEE5)
    static let usageWarning = DeskTheme.color(0xE3B177, 0xB86F1F)
    static let usageNormal = DeskTheme.color(0x89C9AF, 0x258666)

    static func label(
        _ text: String = "", _ size: CGFloat = 12, _ color: NSColor = fg,
        _ weight: NSFont.Weight = .regular
    ) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = face(size, weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = 1
        return l
    }
    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
}

private class KitAIView: NSView {
    override var isFlipped: Bool { true }
    init(_ bg: NSColor, _ radius: CGFloat = 0) {
        super.init(frame: .zero)
        clipsToBounds = true
        wantsLayer = true
        kdBackground(bg)
        layer?.cornerRadius = radius
    }
    required init?(coder: NSCoder) { fatalError() }
}

private final class KitAIButton: NSButton {
    var handler: (() -> Void)?
    var normal: NSColor = .clear { didSet { updateColor() } }
    var hover = KitAIStyle.line
    private var hot = false
    private var tracking: NSTrackingArea?

    init(_ system: String, _ tooltip: String, _ size: CGFloat = 13, _ text: String = "") {
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        bezelStyle = .smallSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 5
        font = face(12)
        self.title = text
        image = KitAIStyle.symbol(system, size)
        imagePosition = text.isEmpty ? .imageOnly : .imageLeading
        toolTip = tooltip
        contentTintColor = KitAIStyle.muted
        target = self
        action = #selector(activate)
        setAccessibilityLabel(tooltip)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func activate() { handler?() }
    func caption(_ text: String, color: NSColor, size: CGFloat = 12, weight: NSFont.Weight = .regular) {
        imageHugsTitle = true
        attributedTitle = NSAttributedString(
            string: text, attributes: [.font: face(size, weight), .foregroundColor: color])
        contentTintColor = color
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // A click on a decorative SF Symbol should activate its whole button.
        super.hitTest(point) == nil ? nil : self
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self,
            userInfo: nil)
        tracking = next
        addTrackingArea(next)
    }
    private func updateColor() { kdBackground(hot && isEnabled ? hover : normal) }
    override func mouseEntered(with event: NSEvent) {
        hot = true
        updateColor()
    }
    override func mouseExited(with event: NSEvent) {
        hot = false
        updateColor()
    }
}

private final class KitAIInput: NSTextView {
    var submit: (() -> Void)?
    var focus: ((Bool) -> Void)?
    private let draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focus?(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { focus?(false) }
        return ok
    }
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76) && !hasMarkedText() {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift) || flags.contains(.option) { insertNewline(nil) } else { submit?() }
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class KitAIPlaceholder: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class KitAISettings: NSView, NSTextFieldDelegate {
    private let store: KitAIProfiles
    private let loadToken: Bool
    let provider = NSPopUpButton(frame: .zero, pullsDown: false)
    let address = NSTextField()
    let model = NSTextField()
    let deepSeekModel = NSComboBox()
    private let reloadModels = KitAIButton("arrow.clockwise", "刷新 DeepSeek 模型列表", 12, " 刷新")
    private var lookup: KitAITransfer?
    private(set) var available = [KitDeepSeekModel]()
    private let initialDeepSeek: [KitDeepSeekModel]
    private let currentDeepSeek: String?
    let key = NSSecureTextField()
    let remember = NSButton(checkboxWithTitle: "将密钥保存到这台 Mac 的钥匙串", target: nil, action: nil)
    private let note = KitAIStyle.label("", 12, KitAIStyle.muted)
    private let tip = KitAIStyle.label("", 12, KitAIStyle.muted)
    private let account = KitAIView(.clear)
    private let console = KitAIButton("arrow.up.right", "登录服务商控制台", 11, "登录")
    private let path = KitAIStyle.label("", 12, KitAIStyle.muted)
    private(set) var executable = CodexSetup.path
    private(set) var harnessPath = HarnessSetup.path
    private let harnessSettings = KitAIView(.clear)
    private let harnessLocation = KitAIStyle.label("", 12, KitAIStyle.muted)
    private var apiFields: [NSView] = []
    private var vendor: KitAIVendor { KitAIVendor.allCases[max(0, provider.indexOfSelectedItem)] }
    override var isFlipped: Bool { true }
    init(_ store: KitAIProfiles, selected: KitAIVendor, loadToken: Bool = true,
         deepSeek: [KitDeepSeekModel] = [], activeID: String? = nil) {
        self.store = store
        initialDeepSeek = deepSeek
        currentDeepSeek = activeID
        self.loadToken = loadToken
        super.init(frame: NSRect(x: 0, y: 0, width: 402, height: 256))
        provider.menu?.font = face(12)
        provider.addItems(withTitles: KitAIVendor.allCases.map(\.rawValue))
        provider.selectItem(withTitle: selected.rawValue)
        provider.target = self
        provider.action = #selector(loadProfile)
        address.delegate = self
        address.placeholderString = "https://example.com/v1"
        model.placeholderString = "请填写模型 ID"
        for (i, pair) in [("服务商", provider as NSControl), ("服务地址", address), ("模型 ID", model), ("API Key", key)]
            .enumerated()
        {
            let label = KitAIStyle.label(pair.0, 12, KitAIStyle.fg, .medium)
            let y = CGFloat(i * 36)
            label.frame = NSRect(x: 0, y: y + 5, width: 65, height: 20)
            pair.1.frame = NSRect(x: 70, y: y, width: 332, height: 25)
            pair.1.font = face(12)
            addSubview(label)
            addSubview(pair.1)
            if i > 0 { apiFields += [label, pair.1] }
        }
        key.delegate = self
        deepSeekModel.frame = NSRect(x: 70, y: 72, width: 258, height: 25)
        deepSeekModel.font = face(12)
        deepSeekModel.placeholderString = "选择模型或输入 ID"
        deepSeekModel.setAccessibilityLabel("DeepSeek 模型 ID")
        deepSeekModel.isEditable = true
        deepSeekModel.completes = false
        deepSeekModel.numberOfVisibleItems = 8
        addSubview(deepSeekModel)
        reloadModels.frame = NSRect(x: 336, y: 71, width: 66, height: 26)
        reloadModels.normal = KitAIStyle.softFill
        reloadModels.handler = { [weak self] in self?.refreshModels() }
        addSubview(reloadModels)
        remember.font = face(12)
        remember.frame = NSRect(x: 68, y: 143, width: 334, height: 24)
        note.frame = NSRect(x: 70, y: 171, width: 332, height: 18)
        tip.frame = NSRect(x: 70, y: 191, width: 332, height: 18)
        addSubview(remember)
        addSubview(note)
        addSubview(tip)
        let button = NSButton(title: "恢复预设", target: self, action: #selector(reset))
        button.frame = NSRect(x: 63, y: 217, width: 94, height: 29)
        button.controlSize = .small
        button.font = face(12)
        addSubview(button)
        console.frame = NSRect(x: 170, y: 217, width: 162, height: 28)
        console.imagePosition = .imageTrailing
        console.normal = KitAIStyle.accentFill
        console.handler = { [weak self] in
            guard let url = self?.vendor.accountURL else { return }
            NSWorkspace.shared.open(url)
        }
        addSubview(console)
        apiFields += [remember, note, tip, button]
        addSubview(account)
        account.frame = NSRect(x: 0, y: 39, width: 402, height: 210)
        let heading = KitAIStyle.label("使用 ChatGPT 账号", 13, KitAIStyle.fg, .medium)
        let explanation = KitAIStyle.label("保存后，在对话中打开浏览器登录本机 Codex。")
        let choose = KitAIButton("folder", "选择 Codex 程序", 12, " 选择程序…")
        let automatic = KitAIButton("arrow.counterclockwise", "恢复自动查找 Codex", 12, " 自动查找")
        let help = KitAIButton("arrow.up.right", "打开 Codex 安装说明", 11, " 安装说明")
        heading.frame = NSRect(x: 70, y: 4, width: 332, height: 22)
        explanation.frame = NSRect(x: 70, y: 30, width: 332, height: 22)
        path.frame = NSRect(x: 70, y: 76, width: 332, height: 20)
        path.lineBreakMode = .byTruncatingMiddle
        account.addSubview(heading)
        account.addSubview(explanation)
        account.addSubview(path)
        for (i, b) in [choose, automatic, help].enumerated() {
            b.frame = NSRect(x: 70 + CGFloat(i) * 108, y: 105, width: 102, height: 28)
            b.normal = KitAIStyle.softFill
            b.caption(b.title, color: KitAIStyle.pale)
            account.addSubview(b)
        }
        choose.handler = { [weak self] in
            if let file = CodexSetup.choose() { self?.setExecutable(file) }
        }
        automatic.handler = { [weak self] in self?.setExecutable("") }
        help.handler = CodexSetup.instructions
        setExecutable(executable)
        setupHarness()
        loadProfile()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func setupHarness() {
        addSubview(harnessSettings)
        harnessSettings.frame = account.frame
        let title = KitAIStyle.label("本机 DeepSeek Harness", 13, KitAIStyle.fg, .medium)
        let auth = KitAIStyle.label("请在官方 Harness 中登录或配置 API Key。")
        let info = KitAIStyle.label("每个对话对应一个原生会话，记录由 Harness 保存。")
        let privacy = KitAIStyle.label("默认只读。涉及额外权限时，请核对后再允许。")
        for (i, text) in [title, auth, info, privacy].enumerated() {
            text.frame = NSRect(x: 40, y: 2 + 23 * CGFloat(i), width: 360, height: 21)
            harnessSettings.addSubview(text)
        }
        harnessLocation.frame = NSRect(x: 40, y: 105, width: 360, height: 20)
        harnessLocation.lineBreakMode = .byTruncatingMiddle
        harnessSettings.addSubview(harnessLocation)
        let choose = KitAIButton("folder", "选择 DeepSeek Harness 或 dsh", 12, " 选择程序…")
        let auto = KitAIButton("arrow.counterclockwise", "自动查找 dsh", 12, " 自动查找")
        let help = KitAIButton("arrow.up.right", "打开官方安装说明", 11, " 安装说明")
        for (i, b) in [choose, auto, help].enumerated() {
            b.frame = NSRect(x: 40 + CGFloat(i) * 118, y: 137, width: 110, height: 28)
            b.normal = KitAIStyle.softFill
            b.caption(b.title, color: KitAIStyle.pale)
            harnessSettings.addSubview(b)
        }
        choose.handler = { [weak self] in
            if let file = HarnessSetup.choose() { self?.showHarnessPath(file) }
        }
        auto.handler = { [weak self] in self?.showHarnessPath("") }
        help.handler = HarnessSetup.instructions
    }
    private func showHarnessPath(_ file: String) {
        harnessPath = file
        let found = HarnessSetup.resolve(file)
        harnessLocation.stringValue = found?.path ?? "未找到 dsh，请先安装或选择程序"
        harnessLocation.toolTip = harnessLocation.stringValue
        harnessLocation.textColor = found == nil ? KitAIStyle.failure : KitAIStyle.muted
    }
    private func setExecutable(_ file: String) {
        executable = file
        path.stringValue = file.isEmpty ? "程序路径 · 自动查找" : file
        path.toolTip = path.stringValue
    }
    deinit { lookup?.cancel() }
    private func setChoices(_ models: [KitDeepSeekModel], current: String) {
        available = models
        deepSeekModel.removeAllItems()
        let choices = KitDeepSeekModel.choices(models, current: current)
        deepSeekModel.addItems(withObjectValues: choices.map(\.id))
        deepSeekModel.stringValue = current
        deepSeekModel.toolTip = choices.map(\.label).joined(separator: "\n")
    }
    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
        reloadModels.isEnabled = true
    }
    private func refreshModels() {
        guard vendor == .deepSeek, lookup == nil else { return }
        do {
            let request = try KitDeepSeekModel.request(candidate, token: secret)
            let task = KitAITransfer(models: { [weak self] result in
                guard let self else { return }
                self.lookup = nil
                self.reloadModels.isEnabled = true
                switch result {
                case .success(let models):
                    self.setChoices(models, current: self.deepSeekModel.stringValue)
                    self.tip.stringValue = "已读取 \(models.count) 个模型，可下拉选择或填写 ID。"
                case .failure(let error): self.tip.stringValue = error.localizedDescription
                }
            })
            lookup = task
            reloadModels.isEnabled = false
            tip.stringValue = "正在读取 DeepSeek 模型…"
            task.start(request)
        } catch { tip.stringValue = error.localizedDescription }
    }
    @objc private func loadProfile() {
        cancelLookup()
        let isCodex = vendor == .codex
        let local = isCodex || vendor == .harness
        account.isHidden = !isCodex
        harnessSettings.isHidden = vendor != .harness
        if vendor == .harness { showHarnessPath(harnessPath) }
        for field in apiFields { field.isHidden = local }
        model.isHidden = local || vendor == .deepSeek
        deepSeekModel.isHidden = vendor != .deepSeek
        reloadModels.isHidden = vendor != .deepSeek
        console.isHidden = vendor.accountURL == nil
        if let url = vendor.accountURL {
            let name = "登录 " + vendor.rawValue
            console.caption(name + "  ", color: KitAIStyle.pale)
            console.toolTip = name + " · " + (url.host ?? "")
            console.setAccessibilityLabel(name)
        }
        key.stringValue = ""
        guard !local else { return }
        let cfg = store.profile(vendor)
        populate(cfg)
        if vendor == .deepSeek {
            setChoices(initialDeepSeek, current: currentDeepSeek ?? cfg.model)
        }
        if loadToken && !cfg.base.isEmpty {
            do { key.stringValue = try store.token(for: cfg) } catch {
                tip.stringValue = error.localizedDescription
            }
        }
    }
    @objc private func reset() { populate(vendor.preset) }
    private func populate(_ cfg: KitAIConfig) {
        address.stringValue = cfg.base
        model.stringValue = cfg.model
        cancelLookup()
        setChoices([], current: cfg.vendor == .deepSeek ? cfg.model : "")
        key.stringValue = ""
        key.placeholderString = cfg.acceptsEmptyKey ? "无需鉴权时留空" : "填写该服务商的 API Key"
        remember.state = cfg.remember ? .on : .off
        let interface =
            cfg.vendor == .claude
            ? "Claude Messages 接口，自动补全 /messages" : "兼容 Chat Completions，自动补全 /chat/completions"
        address.toolTip = interface
        note.stringValue = cfg.vendor.accountURL == nil ? interface : "网页登录不会授权接口。登录控制台后请填写 API Key。"
        tip.stringValue = cfg.vendor == .ollama ? "请先启动 Ollama 并填写已安装的模型名。" : "未勾选时密钥仅本次有效。清空可移除。"
    }
    func controlTextDidChange(_ obj: Notification) {
        if vendor == .deepSeek {
            cancelLookup()
            setChoices([], current: deepSeekModel.stringValue)
            tip.stringValue = "选择预设、填写 ID 或点击刷新读取模型。"
        }
        if obj.object as? NSTextField === address {
            key.stringValue = ""
            tip.stringValue = "地址已更改，请核对域名后重新填写密钥。"
        }
    }
    var candidate: KitAIConfig {
        if vendor == .codex || vendor == .harness { return vendor.preset }
        var base = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return KitAIConfig(
            vendor: vendor, base: base,
            model: (vendor == .deepSeek ? deepSeekModel.stringValue : model.stringValue)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            remember: remember.state == .on && !secret.isEmpty)
    }
    var secret: String { key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
}

// A message can expose several code blocks. Insert acts only on the block chosen
// by the user. It never runs the generated text or saves the document.
private final class KitAIMessage: KitAIView {
    private let heading: NSTextField
    private let body = NSTextField(wrappingLabelWithString: "")
    private let copy = KitAIButton("doc.on.doc", "复制消息", 11)
    private let insert = KitAIButton("text.insert", "将代码插入编辑器", 12)
    private let bar = KitAIView(KitAIStyle.line)
    private var plain: String
    private let isUser: Bool
    private var snippets: [String] = []
    var onInsert: ((String) -> Void)?
    init(_ text: String, title: String, answer: Bool, issue: Bool = false, details: String? = nil) {
        plain = text
        isUser = !answer && !issue
        heading = KitAIStyle.label(
            title, 12, issue ? KitAIStyle.failure : (answer ? KitAIStyle.pale : KitAIStyle.muted), .medium
        )
        super.init(isUser ? KitAIStyle.field : .clear, isUser ? 18 : 0)
        if answer {
            heading.toolTip = details ?? title
            heading.setAccessibilityHelp(details ?? title)
        }
        let display = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3.5
        paragraph.lineBreakMode = .byCharWrapping
        let prose: [NSAttributedString.Key: Any] = [
            .foregroundColor: KitAIStyle.fg, .font: face(13), .paragraphStyle: paragraph,
        ]
        let code: [NSAttributedString.Key: Any] = [
            .foregroundColor: KitAIStyle.code,
            .font: codeFace(12), .paragraphStyle: paragraph,
        ]
        var block: [String]? = nil
        for raw in text.components(separatedBy: "\n") {
            if answer && raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let lines = block {
                    if !lines.isEmpty && snippets.count < 24 { snippets.append(lines.joined(separator: "\n")) }
                    block = nil
                } else {
                    block = []
                }
                continue
            }
            if block != nil { block?.append(raw) }
            let prefix = display.length == 0 ? "" : "\n"
            display.append(NSAttributedString(string: prefix + raw, attributes: block != nil ? code : prose))
        }
        body.font = face(13)
        body.attributedStringValue =
            display.length == 0 ? NSAttributedString(string: text, attributes: prose) : display
        body.isSelectable = true
        body.lineBreakMode = .byCharWrapping
        body.maximumNumberOfLines = 0
        body.cell?.wraps = true
        copy.handler = { [weak self] in
            guard let self else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(self.plain, forType: .string)
            self.copy.image = KitAIStyle.symbol("checkmark", 11)
        }
        insert.isHidden = snippets.isEmpty
        insert.handler = { [weak self] in self?.selectBlock() }
        for view in [heading, body, copy, insert, bar] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func selectBlock() {
        if snippets.count == 1 {
            onInsert?(snippets[0])
            return
        }
        let menu = workMenu()
        for (i, s) in snippets.enumerated() {
            let item = NSMenuItem(
                title: "代码块 \(i+1)　" + String(s.prefix(24)).replacingOccurrences(of: "\n", with: " "),
                action: #selector(insertBlock(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: insert.bounds.maxY), in: insert)
    }
    @objc private func insertBlock(_ sender: NSMenuItem) { onInsert?(snippets[sender.tag]) }
    func updateText(_ text: String) {
        plain = text
        body.stringValue = text
        body.textColor = KitAIStyle.fg
        body.frame.size.height = 0
    }
    func arrange(_ total: CGFloat, at y: CGFloat) -> CGFloat {
        let width = isUser ? max(160, min(total - 18, max(0.76 * total, min(256, total - 18)))) : total
        let w = max(140, width - 28)
        let bodyHeight: CGFloat
        if body.frame.width == w && body.frame.height > 0 {
            bodyHeight = body.frame.height
        } else {
            body.preferredMaxLayoutWidth = w
            bodyHeight =
                ceil(body.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 1_000_000)).height ?? 22)
                + 5
        }
        let height = bodyHeight + 49
        frame = NSRect(x: isUser ? max(0, total - width - 12) : 0, y: y + 8, width: width, height: height)
        heading.frame = NSRect(x: 14, y: 12, width: w - 50, height: 19)
        copy.frame = NSRect(x: width - 37, y: 8, width: 24, height: 24)
        insert.frame = NSRect(x: width - 64, y: 8, width: 24, height: 24)
        body.frame = NSRect(x: 14, y: 35, width: w, height: bodyHeight)
        bar.frame = NSRect(x: 14, y: height - 1, width: w, height: 1)
        bar.isHidden = true
        return height + 15
    }
}

// Retain only plain conversation data for inactive chats. Their text views and
// attributed strings are rebuilt when selected. Credentials belong to KitAIProfiles.
private struct KitModelSelection: Equatable {
    let vendor: KitAIVendor
    let name: String
    let id: String?
    var effort: String? = nil
    var label: String { vendor.rawValue + "  ·  " + name }
    var detail: String {
        label + "\n请求模型 ID　" + (id ?? "由服务选择，未指定 ID") + (effort.map { "\n请求推理强度　" + $0 } ?? "")
    }

    static func reported(_ value: String?, requested: String?) -> String {
        guard let value, !value.isEmpty else { return "服务未提供模型 ID" }
        guard let requested else { return value + "（默认路由）" }
        return value + (value == requested ? "（与请求一致）" : "（与请求不同）")
    }
}

// Permission belongs to this live row only. Never store it with the transcript.
// Check the selected folder again before each turn and each approval.
private struct KitAgentFolder: Equatable {
    let url: URL
    private let volume: UInt64
    private let inode: UInt64
    init(_ selection: URL) throws {
        let fm = FileManager.default
        guard selection.isFileURL, selection.host?.isEmpty != false else { throw KitAIFailure("请选择本机目录。") }
        let root = selection.standardizedFileURL.resolvingSymlinksInPath()
        guard root.path != "/" else { throw KitAIFailure("请选择具体的项目文件夹。") }
        let attrs = try fm.attributesOfItem(atPath: root.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              let volume = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              fm.isReadableFile(atPath: root.path), fm.isWritableFile(atPath: root.path),
              fm.isExecutableFile(atPath: root.path)
        else { throw KitAIFailure("请选择可以读写的本机文件夹。") }
        self.url = root
        self.volume = volume.uint64Value
        self.inode = inode.uint64Value
    }
    var current: Bool { (try? KitAgentFolder(url)) == self }
}

private final class KitAIChat {
    var agentFolder: KitAgentFolder?
    let conversation = CodexConversation()
    var harnessConversation = HarnessConversation()
    var apiIdentity: String?
    var total = 0
    var writes: [ChatTurn] = []
    var tracking = false
    var state: ChatState {
        ChatState(number: number, config: config, topic: topic, draft: draft,
                  unsent: unsentQuestion, pending: pendingQuestion, partial: partial.isEmpty ? nil : partial,
                  modelID: modelID, effort: effort, apiEffort: apiEffort, codex: conversation.persisted,
                  harness: harnessConversation.persisted, apiIdentity: apiIdentity, web: webPage != nil,
                  link: webPage?.savedLink, activation: lastActivation, total: total, unread: unread)
    }
    var harnessCatalog: HarnessCatalog?
    var preparingHarness = false
    var harnessError: String?
    var harnessModel: CodexModel? { harnessCatalog?.models.first { $0.id == modelID } }
    var webPage: ChatGPTView?
    var lastActivation: Int = 0
    var historyBytes = 0
    var omitted = false
    func record(_ exchange: KitAIExchange, caption: String) {
        total += 1
        if tracking { writes.append(ChatTurn(exchange: exchange, caption: caption)) }
        cache(exchange, caption: caption)
    }
    func cache(_ exchange: KitAIExchange, caption: String) {
        history.append(exchange)
        labels.append(caption)
        historyBytes += exchange.byteCount
        while history.count > 1 && (history.count > KitAIProtocol.maxExchanges || historyBytes > KitAIProtocol.historyBudget) {
            historyBytes -= history.removeFirst().byteCount
            labels.removeFirst()
            omitted = true
        }
    }
    let number: Int
    var config: KitAIConfig
    var draft = ""
    var pendingQuestion: String?
    var unsentQuestion: String?
    var apiEffort: String?
    var attachment: (name: String, text: String)?
    var history: [KitAIExchange] = []
    var labels: [String] = []
    var job: KitAIJob?
    var requestID = 0
    var modelID: String?
    var effort: String?
    var partial = ""
    var timing = ""
    var first: TimeInterval?
    var pendingModel: KitModelSelection?
    var directoryModel: KitModelSelection?
    var pendingCaption: String?
    var failure: String?
    var unread = false
    var topic = ""
    init(_ number: Int, _ config: KitAIConfig) {
        self.number = number
        self.config = config
    }
    var pristine: Bool { agentFolder == nil && webPage == nil && !conversation.hasStarted && !harnessConversation.hasStarted && !preparingHarness && pendingQuestion == nil && unsentQuestion == nil && history.isEmpty && draft.isEmpty && job == nil && attachment == nil && failure == nil }
    var title: String { topic.isEmpty ? "新对话 " + String(number) : topic }
    var caption: String { attachment.map { "你  ·  " + $0.name } ?? "你" }
    var modelName: String {
        if webPage != nil { return "ChatGPT  ·  官网" }
        if config.vendor == .harness {
            return "Harness  ·  " + (harnessModel?.name ?? "DeepSeek")
        }
        return config.vendor == .codex
            ? "Codex  ·  " + (modelID ?? "默认模型") : config.vendor.rawValue + "  ·  " + config.model
    }
    deinit { job?.cancel() }
}

private enum CodexPhase: Equatable {
    case checking, authorizing
    case ready(CodexStatus)

    var label: String {
        switch self {
        case .checking: return "检测中"
        case .authorizing: return "登录中"
        case .ready(.signedIn): return "已登录"
        case .ready(.signedOut): return "未登录"
        case .ready(.apiKey): return "API Key"
        case .ready(.missing): return "未找到"
        case .ready(.unavailable): return "不可用"
        }
    }
    var color: NSColor {
        switch self {
        case .ready(.signedIn): return KitAIStyle.success
        case .checking, .authorizing: return KitAIStyle.pale
        default: return KitAIStyle.pending
        }
    }
}

private final class CodexSignIn: KitAIView {
    private let mark = NSImageView()
    private let heading = KitAIStyle.label("", 17, KitAIStyle.fg, .medium)
    private let hint = KitAIStyle.label("", 12, KitAIStyle.muted)
    let action = KitAIButton("arrow.up.right", "登录 ChatGPT", 12, "登录 ChatGPT")
    let guide = KitAIButton("arrow.up.right", "打开 Codex 安装说明", 10, "安装说明")
    init() {
        super.init(.clear)
        mark.image = KitAIStyle.symbol("terminal", 27, .medium)
        mark.contentTintColor = KitAIStyle.textBlue
        heading.alignment = .center
        hint.alignment = .center
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping
        action.imagePosition = .imageTrailing
        action.normal = KitAIStyle.fg
        action.layer?.cornerRadius = 17
        action.hover = KitAIStyle.primaryHover
        guide.caption("安装说明  ", color: KitAIStyle.textBlue)
        guide.imagePosition = .imageTrailing
        guide.handler = CodexSetup.instructions
        for view in [mark, heading, hint, action, guide] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func update(_ phase: CodexPhase, error: String?) {
        let caption: String
        switch phase {
        case .ready(.signedIn): return
        case .checking:
            heading.stringValue = "正在检测本机 Codex"
            hint.stringValue = "正在检查 ChatGPT 登录状态…"
            caption = "检测中…"
        case .authorizing:
            heading.stringValue = "请在浏览器中登录"
            hint.stringValue = "授权完成后会自动返回对话。"
            caption = "取消登录"
        case .ready(.missing):
            heading.stringValue = "未找到本机 Codex"
            hint.stringValue = "安装 Codex CLI 后，重新检测或选择程序。"
            caption = "选择 Codex 程序…"
        case .ready(.unavailable):
            heading.stringValue = "无法检测 Codex"
            hint.stringValue = "请检查程序路径或更新 Codex CLI。"
            caption = "选择 Codex 程序…"
        case .ready(.apiKey), .ready(.signedOut):
            heading.stringValue = "连接 Codex"
            hint.stringValue =
                phase == .ready(.apiKey)
                ? "本机 Codex 使用 API Key。登录将切换到 ChatGPT 账号。"
                : "在浏览器中授权，本机 Codex 会保存登录状态。"
            caption = "登录 ChatGPT"
        }
        if let error { hint.stringValue = error }
        hint.toolTip = hint.stringValue
        hint.textColor = error == nil ? KitAIStyle.muted : KitAIStyle.failure
        action.isEnabled = phase != .checking
        action.image = phase == .authorizing || phase == .checking ? nil : KitAIStyle.symbol("arrow.up.right", 12)
        action.caption(
            caption + (action.image == nil ? "" : "  "), color: KitAIStyle.field, size: 13, weight: .medium)
        action.toolTip = caption
        action.setAccessibilityLabel(caption)
        guide.isHidden = phase != .ready(.missing) && phase != .ready(.unavailable)
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = max(170, bounds.width)
        let h = bounds.height
        let showMark = h >= (guide.isHidden ? 173 : 202)
        let wrap = hint.intrinsicContentSize.width > w - 26
        let y = max(0, floor((h - (showMark ? 48 : 0) - (wrap ? 117 : 101) - (guide.isHidden ? 0 : 30)) * 0.46))
        mark.isHidden = !showMark
        mark.frame = NSRect(x: 0, y: y, width: w, height: 34)
        let top = y + (showMark ? 48 : 0)
        heading.frame = NSRect(x: 6, y: top, width: w - 12, height: 24)
        hint.frame = NSRect(x: 13, y: top + 31, width: w - 26, height: wrap ? 36 : 19)
        action.frame = NSRect(x: floor((w - 170) / 2), y: top + (wrap ? 79 : 63), width: 170, height: 34)
        guide.frame = NSRect(x: floor((w - 104) / 2), y: action.frame.maxY + 5, width: 104, height: 25)
    }
}

private final class KitAIIndexRow: KitAIView {
    let choose = KitAIButton("bubble.left", "打开会话")
    let remove = KitAIButton("xmark", "归档对话，可在历史对话中恢复", 10)
    let heading = KitAIStyle.label("", 13, KitAIStyle.fg, .regular)
    let detail = KitAIStyle.label("", 12, KitAIStyle.muted)
    let state = KitAIStyle.label("", 12, KitAIStyle.muted)
    let symbol = NSImageView()
    init() {
        super.init(.clear)
        choose.image = nil
        choose.imagePosition = .noImage
        addSubview(choose)
        addSubview(remove)
        [heading, detail, state, symbol].forEach { choose.addSubview($0) }
        state.alignment = .right
        remove.contentTintColor = KitAIStyle.muted
    }
    required init?(coder: NSCoder) { fatalError() }
    func display(_ chat: KitAIChat, selected: Bool, configured: Bool) {
        let accent = KitAIStyle.textBlue
        let status: (String, NSColor)
        if chat.webPage != nil {
            status = ("网页", KitAIStyle.muted)
        } else if chat.job != nil {
            status = ("回复中", KitAIStyle.pending)
        } else if chat.preparingHarness {
            status = ("连接中", KitAIStyle.pending)
        } else if chat.failure != nil || chat.harnessError != nil {
            status = ("失败", KitAIStyle.failure)
        } else if chat.unread {
            status = ("新回复", KitAIStyle.success)
        } else if !chat.draft.isEmpty || chat.attachment != nil {
            status = ("草稿", KitAIStyle.pale)
        } else if !configured && chat.config.vendor == .codex {
            status = ("待登录", KitAIStyle.pending)
        } else if !configured {
            status = ("待配置", KitAIStyle.pending)
        } else if chat.history.isEmpty {
            status = ("未开始", KitAIStyle.muted)
        } else {
            status = (String(chat.total) + " 轮", KitAIStyle.muted)
        }
        heading.stringValue = chat.title
        detail.stringValue = chat.modelName
        state.stringValue = status.0
        state.textColor = status.1
        choose.normal = selected ? KitAIStyle.selected : .clear
        choose.hover = selected ? KitAIStyle.selectedHover : KitAIStyle.line
        choose.toolTip = chat.title + "\n" + chat.modelName + "\n" + chat.config.hostLabel
        choose.setAccessibilityLabel("打开 " + chat.title + "，" + chat.modelName)
        symbol.image = KitAIStyle.symbol(
            chat.job != nil ? "ellipsis.bubble" : (selected ? "bubble.left.fill" : "bubble.left"), 14)
        symbol.contentTintColor = selected ? accent : KitAIStyle.muted
        heading.textColor = selected ? KitAIStyle.selectedTitle : KitAIStyle.fg
        detail.textColor = selected ? KitAIStyle.selectedDetail : KitAIStyle.muted
    }
    override func layout() {
        super.layout()
        let w = max(160, bounds.width)
        choose.frame = bounds
        remove.frame = NSRect(x: w - 24, y: 13, width: 21, height: 22)
        symbol.frame = NSRect(x: 8, y: 14, width: 18, height: 20)
        // Button subviews use AppKit's original coordinate system.
        heading.frame = NSRect(x: 32, y: choose.isFlipped ? 5 : 24, width: w - 109, height: 19)
        detail.frame = NSRect(x: 32, y: choose.isFlipped ? 25 : 5, width: w - 59, height: 18)
        state.frame = NSRect(x: w - 73, y: choose.isFlipped ? 6 : 24, width: 45, height: 18)
    }
}

private final class KitAIIndex: KitAIView {
    let past = KitAIButton("clock.arrow.circlepath", "历史对话与归档", 13)
    let add = KitAIButton("plus", "新建对话", 13)
    let settings = KitAIButton("gearshape", "AI 账号与模型", 13)
    let vendors = KitAIButton("chevron.down", "选择 AI 服务商", 10)
    let header = KitAIButton("terminal", "打开 Codex 对话")
    let divider = KitAIView(KitAIStyle.line)
    let scroll = NSScrollView()
    let list = KitAIView(.clear)
    let tips = KitAIStyle.label("", 12, KitAIStyle.muted)
    let quickTitle = KitAIStyle.label("快速启动", 12, KitAIStyle.muted)
    var quick: [KitAIButton] = []
    var rows: [KitAIIndexRow] = []
    var select: ((KitAIChat) -> Void)?
    var close: ((KitAIChat) -> Void)?
    var launch: ((KitAIVendor) -> Void)?
    private var visibleSelection = -1
    private var followSelection = false
    init() {
        super.init(KitAIStyle.bg)
        [header, divider, past, add, settings, vendors, scroll, tips, quickTitle].forEach { addSubview($0) }
        header.image = nil
        header.imagePosition = .noImage
        header.alignment = .left
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        vendors.attributedTitle = NSAttributedString(
            string: "选择 AI  ",
            attributes: [
                .font: face(12), .foregroundColor: KitAIStyle.pale,
            ])
        vendors.imagePosition = .imageTrailing
        vendors.contentTintColor = KitAIStyle.pale
        for v in [KitAIVendor.openAI, .claude, .gemini, .deepSeek] {
            let b = KitAIButton("sparkles", "新建 " + v.rawValue + " 对话", 12)
            b.image = nil
            b.imagePosition = .noImage
            b.normal = KitAIStyle.softFill
            b.hover = KitAIStyle.softHover
            b.attributedTitle = NSAttributedString(
                string: v.rawValue,
                attributes: [
                    .font: face(12), .foregroundColor: KitAIStyle.fg,
                ])
            b.handler = { [weak self] in self?.launch?(v) }
            addSubview(b)
            quick.append(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh(_ all: [KitAIChat], _ selected: KitAIChat, phase: CodexPhase, configured: (KitAIChat) -> Bool) {
        let label = NSMutableAttributedString(
            string: "Codex  ", attributes: [.font: face(13, .medium), .foregroundColor: KitAIStyle.fg])
        label.append(
            NSAttributedString(
                string: phase.label, attributes: [.font: face(11), .foregroundColor: phase.color]))
        header.attributedTitle = label
        header.toolTip = "打开 Codex 对话 · ChatGPT " + phase.label
        header.setAccessibilityLabel(header.toolTip)
        if rows.count != all.count { followSelection = true }
        while rows.count > all.count { rows.removeLast().removeFromSuperview() }
        while rows.count < all.count {
            let row = KitAIIndexRow()
            list.addSubview(row)
            rows.append(row)
        }
        for (i, chat) in all.enumerated() {
            let row = rows[i]
            row.display(chat, selected: chat === selected, configured: configured(chat))
            row.choose.handler = { [weak self, weak chat] in if let chat { self?.select?(chat) } }
            row.remove.handler = { [weak self, weak chat] in if let chat { self?.close?(chat) } }
            if chat === selected && i != visibleSelection {
                visibleSelection = i
                followSelection = true
            }
        }
        if selected.webPage != nil {
            tips.stringValue = "ChatGPT 官网 · 网页登录与 Codex 分开"
        } else if selected.config.vendor == .harness {
            tips.stringValue = selected.harnessError ?? "每个对话对应一个 Harness 原生会话"
        } else if selected.config.vendor == .codex {
            switch phase {
            case .ready(.missing), .ready(.unavailable): tips.stringValue = "打开 Codex 对话，选择本机程序"
            case .ready(.signedOut), .ready(.apiKey): tips.stringValue = "打开 Codex 对话，登录 ChatGPT"
            case .ready(.signedIn): tips.stringValue = "对话保存在本机 · 点击时钟查看历史"
            default: tips.stringValue = "ChatGPT " + phase.label + "…"
            }
        } else {
            tips.stringValue = !configured(selected) ? "在设置中配置 API Key" : "对话保存在本机 · 点击时钟查看历史"
        }
        tips.toolTip = tips.stringValue
        needsLayout = true
    }
    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let w = max(200, bounds.width)
        let h = max(100, bounds.height)
        header.frame = NSRect(x: 10, y: 5, width: min(118, w - 160), height: 25)
        past.frame = NSRect(x: w - 149, y: 5, width: 24, height: 25)
        vendors.frame = NSRect(x: w - 122, y: 5, width: 60, height: 25)
        add.frame = NSRect(x: w - 59, y: 5, width: 24, height: 25)
        settings.frame = NSRect(x: w - 32, y: 5, width: 24, height: 25)
        divider.frame = NSRect(x: 0, y: 35, width: w, height: 1)
        let showTips = h >= 121 && rows.count <= 1
        let showQuick = h >= 182 && rows.count <= 1
        tips.isHidden = !showTips
        tips.frame = NSRect(x: 12, y: h - 27, width: w - 24, height: 18)
        quickTitle.isHidden = !showQuick
        let twoRows = w < 288 && h >= 212
        let four = w >= 288 || twoRows
        let y0 = h - (twoRows ? 94 : 62)
        quickTitle.frame = NSRect(x: 12, y: y0 - 25, width: w - 24, height: 18)
        let cols = twoRows ? 2 : (four ? 4 : 3)
        let spacing: CGFloat = 5
        let bw = floor((w - 24 - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        for (i, b) in quick.enumerated() {
            b.isHidden = !showQuick || (!four && i > 2)
            b.frame = NSRect(
                x: 12 + CGFloat(i % cols) * (bw + spacing), y: y0 + CGFloat(i / cols) * 32, width: bw, height: 26)
        }
        let bottom = showQuick ? y0 - 27 : (showTips ? h - 26 : h - 4)
        scroll.frame = NSRect(x: 6, y: 41, width: w - 12, height: max(48, bottom - 41))
        let inner = scroll.contentSize
        list.frame = NSRect(x: 0, y: 0, width: inner.width, height: max(inner.height, CGFloat(rows.count) * 51 - 3))
        for (i, r) in rows.enumerated() {
            r.frame = NSRect(x: 0, y: CGFloat(i) * 51, width: inner.width, height: 48)
        }
        if followSelection && rows.indices.contains(visibleSelection) {
            list.scrollToVisible(rows[visibleSelection].frame)
            followSelection = false
        }
    }
}

final class AssistantPanel: NSView, NSTextViewDelegate {
    var onContext: (() -> (name: String, text: String)?)?
    var onRemoteDirectory: ((@escaping (Result<String, Error>) -> Void) -> Void)?
    private var directoryRequest: UUID?
    #if SFTP_TEST
        var confirmDirectoryFixture: ((String, String) -> Bool)?
    #endif
    var projectFolder: (() -> URL?)?
    #if SFTP_TEST
        var testChooseWorkspace: (() -> URL?)?
        var testApprovalDecision: ((String,String) -> Bool)?
    #endif
    var onInsert: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onExpand: (() -> Void)?
    private let sidebar = KitAIIndex()
    var indexView: NSView { sidebar }
    override var isFlipped: Bool { true }

    private let store: KitAIProfiles
    private var deepSeekModels = [KitDeepSeekModel]()
    private var deepSeekTask: KitAITransfer?
    private var deepSeekStatus = ""
    private var modelTest: KitAIJob?
    private var testID: UUID?
    private var testLabel = ""
    private var current: KitAIChat
    private var sessions: [KitAIChat] = []
    private var serial = 1
    private var archive: ChatHistory?
    private var archiveError: String?
    private var scheduledSave: DispatchWorkItem?
    private var closing = false
    private var knownProfiles: Set<String> = []
    private var config: KitAIConfig { current.config }
    private var active: KitAIJob? { current.job }
    private var codex: KitAICodexClient?
    private var accountJob: KitAIJob?
    private var accountID = 0
    private var phase = CodexPhase.checking
    private var loginError: String?
    private let signIn = CodexSignIn()
    private var server: CodexServer?
    private var harness: HarnessServer?
    #if SFTP_TEST
        var harnessFixture: URL?
    #endif
    private var catalog = CodexCatalog()
    private var webMode: Bool { current.webPage != nil }
    private var activationCounter = 0
    private func mostRecent(_ vendor: KitAIVendor, base: String? = nil) -> KitAIChat? {
        if !webMode && config.vendor == vendor && (base == nil || base == config.base) { return current }
        return sessions.filter { $0.webPage == nil && $0.config.vendor == vendor && (base == nil || $0.config.base == base) }
            .max { $0.lastActivation < $1.lastActivation }
    }
    private let switcher = KitAIView(KitAIStyle.switcher, 17)
    private let webButton = KitAIButton("bubble.left", "切换到 ChatGPT 官网", 13)
    private let harnessButton = KitAIButton("sparkles", "切换到本机 DeepSeek Harness", 13)
    private let codexButton = KitAIButton("chevron.left.forwardslash.chevron.right", "切换到本机 Codex", 13)
    private let external = KitAIButton("arrow.up.right.square", "在浏览器打开 ChatGPT", 14)
    private let usage = KitAIButton("chart.bar", "查看 Codex 用量", 13, " 用量")
    private let usagePanel = NSPopover()
    private let agent = KitAIButton("terminal", "开启 Agent", 12, " Agent")
    private var approvalOpen = false
    private let reasoning = KitAIButton("chevron.down", "选择推理强度", 9)
    private var requestedCodex = false
    private let check = KitAIButton("arrow.clockwise", "重新检测 ChatGPT 登录状态", 11, "重新检测")
    private var needsLogin: Bool { config.vendor == .codex && phase != .ready(.signedIn) }
    private var attachment: (name: String, text: String)? {
        get { current.attachment }
        set { current.attachment = newValue; current.directoryModel = nil }
    }
    private var messages: [KitAIMessage] = []

    private let title = KitAIStyle.label("AI 助手", 13, KitAIStyle.fg, .medium)
    private let plus = KitAIButton("plus", "新对话")
    private let cog = KitAIButton("gearshape", "AI 账号与模型")
    private let close = KitAIButton("xmark", "隐藏 AI 助手", 11)
    private let separator = KitAIView(KitAIStyle.line)
    private let transcript = NSScrollView()
    private let feed = KitAIView(.clear)
    private let empty = KitAIView(.clear)
    private let mark = NSImageView()
    private let welcome = KitAIStyle.label("今天想聊些什么？", 20, KitAIStyle.fg, .medium)
    private let hint = KitAIStyle.label("可附加当前文件或选区", 12, KitAIStyle.muted)
    private var suggestions: [KitAIButton] = []
    private var suggestionLabels: [(icon: NSImageView, name: NSTextField)] = []
    private let composer = KitAIView(KitAIStyle.field, 22)
    private let prompt = KitAIInput()
    private let input = NSScrollView()
    private let placeholder = KitAIPlaceholder(labelWithString: "向 AI 提问…")
    private let model = KitAIButton("chevron.down", "选择服务商或编辑模型", 9)
    private let clip = KitAIButton("plus", "附加当前选区或文件，仅发送一次", 16)
    private let send = KitAIButton("arrow.up", "发送（回车）", 14)
    private let destination = KitAIStyle.label("", 12, KitAIStyle.muted)
    private let activity = KitAIStyle.label("", 12, KitAIStyle.pale)
    private let attached = KitAIButton("xmark.circle.fill", "移除附件", 11)
    private var shouldScroll = false

    init(codex: KitAICodexClient? = nil, store: KitAIProfiles = KitAIProfiles(), historyDirectory: URL? = nil) {
        self.codex = codex
        self.store = store
        current = KitAIChat(1, store.selected)
        super.init(frame: NSRect(x: 0, y: 0, width: 334, height: 600))
        clipsToBounds = true
        wantsLayer = true
        kdBackground(KitAIStyle.bg)
        for v in [
            title, check, plus, cog, close, separator, transcript, empty, composer, destination, activity, attached,
            switcher, usage, agent, external,
        ] {
            addSubview(v)
        }
        sessions = [current]
        switcher.addSubview(webButton)
        switcher.addSubview(codexButton)
        switcher.addSubview(harnessButton)
        harnessButton.handler = { [weak self] in self?.useHarness() }
        webButton.handler = { [weak self] in self?.openWeb() }
        codexButton.handler = { [weak self] in self?.sidebar.header.handler?() }
        usage.caption(" 用量", color: KitAIStyle.fg)
        usage.handler = { [weak self] in self?.openUsage() }
        agent.handler = { [weak self] in self?.agentActions() }
        external.handler = { [weak self] in self?.current.webPage?.browserMenu() }
        sidebar.quick.first?.caption("ChatGPT", color: KitAIStyle.fg)
        sidebar.quick.first?.toolTip = "打开 ChatGPT 官网"
        sidebar.quick.first?.setAccessibilityLabel("打开 ChatGPT 官网")
        sidebar.quick.first?.handler = { [weak self] in self?.openWeb() }
        sidebar.header.handler = { [weak self] in
            guard let self else { return }
            if let chat = self.mostRecent(.codex) {
                self.activate(chat)
            } else {
                self.choose(.codex, alwaysNew: false)
            }
        }
        signIn.action.handler = { [weak self] in self?.accountAction() }
        check.handler = { [weak self] in
            guard let self else { return }
            if self.webMode { self.current.webPage?.reloadChat() } else { self.checkCodex() }
        }
        check.imagePosition = .imageTrailing
        feed.addSubview(signIn)
        sidebar.add.handler = { [weak self] in self?.explicitNewChat() }
        sidebar.past.handler = { [weak self] in self?.showHistory() }
        sidebar.select = { [weak self] chat in self?.activate(chat) }
        sidebar.close = { [weak self] chat in self?.removeChat(chat) }
        sidebar.launch = { [weak self] vendor in self?.choose(vendor, alwaysNew: true) }
        sidebar.settings.handler = { [weak self] in self?.showSettings() }
        sidebar.vendors.handler = { [weak self] in
            guard let self else { return }
            self.chooseVendor(anchor: self.sidebar.vendors)
        }
        plus.handler = { [weak self] in
            guard let self else { return }
            self.explicitNewChat()
        }
        cog.handler = { [weak self] in self?.showSettings() }
        close.handler = { [weak self] in self?.onClose?() }
        transcript.drawsBackground = false
        transcript.hasVerticalScroller = true
        transcript.scrollerStyle = .overlay
        transcript.autohidesScrollers = true
        transcript.documentView = feed
        mark.image = KitAIStyle.symbol("chevron.left.forwardslash.chevron.right", 26, .medium)
        mark.contentTintColor = KitAIStyle.fg
        welcome.alignment = .center
        hint.alignment = .center
        [mark, welcome, hint].forEach { empty.addSubview($0) }
        let items = [
            ("text.alignleft", "解释这段代码", "请解释这段代码的输入、处理步骤与输出。"),
            ("checkmark.circle", "检查代码问题", "请检查代码是否有错误、遗漏的边界条件或性能问题，并给出修复建议。"),
            ("chevron.left.forwardslash.chevron.right", "生成脚本", "请帮我编写一个脚本，需求如下\n"),
        ]
        for (sf, name, sample) in items {
            let b = KitAIButton(sf, name, 13)
            b.normal = KitAIStyle.bg
            b.hover = KitAIStyle.field
            b.layer?.cornerRadius = 16
            b.layer?.borderWidth = 1
            b.kdBorder(KitAIStyle.outline)
            b.alignment = .left
            b.contentTintColor = KitAIStyle.pale
            b.image = nil
            b.imagePosition = .noImage
            let icon = NSImageView(image: KitAIStyle.symbol(sf, 13) ?? NSImage())
            let caption = KitAIStyle.label(name, 13)
            icon.contentTintColor = [KitAIStyle.document, KitAIStyle.analysis, KitAIStyle.idea][suggestions.count]
            b.addSubview(icon)
            b.addSubview(caption)
            suggestionLabels.append((icon, caption))
            b.handler = { [weak self] in
                guard let self else { return }
                if self.prompt.string.isEmpty {
                    self.prompt.string = sample
                } else {
                    self.prompt.string += "\n" + sample
                }
                self.syncState()
                self.focusPrompt()
                self.prompt.setSelectedRange(NSRange(location: (self.prompt.string as NSString).length, length: 0))
            }
            suggestions.append(b)
            empty.addSubview(b)
        }
        configureInput()
        let restored = restoreHistory(historyDirectory)
        checkCodex()
        if !restored { prepareHarness() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        modelTest?.cancel()
        deepSeekTask?.cancel()
        server?.shutdown()
        harness?.shutdown()
        accountJob?.cancel()
        for chat in sessions { chat.job?.cancel() }
    }
    func shutdown() {
        guard !closing else { return }
        current.draft = prompt.string
        checkpoint()
        closing = true
        for chat in sessions { chat.agentFolder = nil }
        scheduledSave?.cancel()
        archive?.close()
        archive = nil
        discardDirectory()
        testID = nil
        modelTest?.cancel()
        modelTest = nil
        deepSeekTask?.cancel()
        deepSeekTask = nil
        usagePanel.performClose(nil)
        for session in sessions { session.webPage?.shutdown() }
        harness?.shutdown()
        harness = nil
        server?.shutdown()
        server = nil
        accountID += 1
        accountJob?.cancel()
        accountJob = nil
        for chat in sessions where chat.job != nil {
            chat.requestID += 1
            chat.job?.cancel()
            chat.job = nil
        }
    }

    private func checkCodex(error: String? = nil) {
        guard !sessions.contains(where: { $0.config.vendor == .codex && $0.job != nil }) else { return }
        if let server, error == nil, sessions.contains(where: { $0.conversation.hasStarted }),
           server.executable == LocalCodex(path: CodexSetup.path).executable {
            server.refresh()
            return
        }
        server?.shutdown()
        server = nil
        catalog = CodexCatalog()
        accountID += 1
        let id = accountID
        accountJob?.cancel()
        accountJob = nil
        loginError = nil
        #if !SFTP_TEST
            if codex == nil || codex is LocalCodex { codex = LocalCodex(path: CodexSetup.path) }
        #endif
        guard let codex else {
            // Desktop fixtures never consult the Mac's Codex account.
            phase = .ready(.signedOut)
            syncState()
            return
        }
        phase = .checking
        syncState()
        accountJob = codex.status { [weak self] status in
            guard let self, self.accountID == id else { return }
            self.accountJob = nil
            self.phase = .ready(status)
            if status != .signedIn { self.sessions.forEach { $0.agentFolder = nil } }
            self.loginError = error
            if self.requestedCodex { self.startServer() }
            self.syncState()
        }
    }

    private func accountAction() {
        switch phase {
        case .checking, .ready(.signedIn): return
        case .authorizing:
            checkCodex()
        case .ready(.missing), .ready(.unavailable):
            guard let file = CodexSetup.choose() else { return }
            UserDefaults.standard.set(file, forKey: CodexSetup.key)
            checkCodex()
        case .ready(.signedOut), .ready(.apiKey):
            guard let codex else { return }
            accountID += 1
            let id = accountID
            phase = .authorizing
            loginError = nil
            syncState()
            accountJob = codex.login { [weak self] result in
                guard let self, self.accountID == id else { return }
                self.accountJob = nil
                switch result {
                case .success: self.checkCodex()
                case .failure(let error): self.checkCodex(error: error.localizedDescription)
                }
            }
        }
    }

    private func configureInput() {
        composer.kdBorder(KitAIStyle.inputEdge)
        composer.layer?.borderWidth = 1
        for v in [input, placeholder, model, clip, send, reasoning] { composer.addSubview(v) }
        input.drawsBackground = false
        input.scrollerStyle = .overlay
        input.hasVerticalScroller = true
        input.autohidesScrollers = true
        prompt.drawsBackground = false
        prompt.font = face(13)
        prompt.textColor = KitAIStyle.fg
        prompt.insertionPointColor = KitAIStyle.fg
        prompt.isRichText = false
        prompt.importsGraphics = false
        prompt.allowsUndo = true
        prompt.isAutomaticQuoteSubstitutionEnabled = false
        prompt.isAutomaticDashSubstitutionEnabled = false
        prompt.isAutomaticSpellingCorrectionEnabled = false
        prompt.isContinuousSpellCheckingEnabled = false
        prompt.isVerticallyResizable = true
        prompt.isHorizontallyResizable = false
        prompt.minSize = .zero
        prompt.maxSize = NSSize(width: 10000, height: CGFloat.greatestFiniteMagnitude)
        prompt.autoresizingMask = .width
        prompt.textContainer?.widthTracksTextView = true
        prompt.textContainer?.containerSize = NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude)
        prompt.textContainerInset = NSSize(width: 0, height: 1)
        prompt.delegate = self
        prompt.submit = { [weak self] in self?.submit() }
        prompt.focus = { [weak self] focus in
            self?.composer.kdBorder(focus ? KitAIStyle.focusEdge : KitAIStyle.idleEdge)
        }
        input.documentView = prompt
        placeholder.font = face(13)
        placeholder.textColor = KitAIStyle.muted
        send.normal = KitAIStyle.fg
        send.hover = KitAIStyle.primaryHover
        send.contentTintColor = KitAIStyle.field
        send.layer?.cornerRadius = 15
        send.handler = { [weak self] in
            guard let self else { return }
            if self.active != nil { self.stop() } else { self.submit() }
        }
        model.handler = { [weak self] in
            guard let self else { return }
            switch self.config.vendor {
            case .codex, .deepSeek, .harness: self.showPicker(self.model)
            default: self.chooseVendor()
            }
        }
        reasoning.handler = { [weak self] in
            guard let self else { return }
            self.showPicker(self.reasoning)
        }
        reasoning.imagePosition = .imageTrailing
        reasoning.cell?.lineBreakMode = .byTruncatingTail
        clip.layer?.cornerRadius = 14
        clip.contentTintColor = KitAIStyle.fg
        model.contentTintColor = KitAIStyle.muted
        model.imagePosition = .imageTrailing
        model.alignment = .left
        model.cell?.lineBreakMode = .byTruncatingMiddle
        clip.toolTip = "附加当前选区、文件或远程目录，仅发送一次"
        clip.setAccessibilityLabel(clip.toolTip)
        clip.handler = { [weak self] in self?.chooseAttachment() }
        attached.handler = { [weak self] in
            self?.attachment = nil
            self?.syncState()
        }
        attached.normal = KitAIStyle.selected
        attached.imagePosition = .imageTrailing
        attached.contentTintColor = KitAIStyle.pale
        attached.cell?.lineBreakMode = .byTruncatingMiddle
        destination.alignment = .center
        destination.lineBreakMode = .byTruncatingMiddle
        destination.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(statusClicked)))
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let w = max(215, bounds.width)
        let h = max(225, bounds.height)
        headerLayout(w)
        if webMode { return }
        let boxH: CGFloat = h < 340 ? 79 : (h < 510 ? 91 : 111)
        let cw = min(780, w - 24)
        let left = floor((w - cw) / 2)
        composer.frame = NSRect(x: left, y: h - boxH - 29, width: cw, height: boxH)
        // Keep mode visible even in narrow windows without shrinking the model picker.
        let inset: CGFloat = agent.isHidden ? 0 : 104
        agent.frame = NSRect(x: left + 2, y: h - 26, width: 96, height: 23)
        destination.frame = NSRect(x: left + inset, y: h - 23, width: cw - inset, height: 17)
        destination.alignment = !agent.isHidden && cw < 500 ? .left : .center
        input.frame = NSRect(x: 12, y: 13, width: cw - 24, height: boxH - 55)
        prompt.minSize = NSSize(width: 0, height: input.contentSize.height)
        if prompt.frame.width != input.contentSize.width || prompt.frame.height < input.contentSize.height {
            prompt.setFrameSize(
                NSSize(width: input.contentSize.width, height: max(input.contentSize.height, prompt.frame.height)))
        }
        placeholder.frame = NSRect(x: 17, y: 14, width: cw - 34, height: 21)
        clip.frame = NSRect(x: 9, y: boxH - 38, width: 28, height: 28)
        let rw: CGFloat =
            reasoning.isHidden ? 0 : min(cw < 255 ? 52 : 104, reasoning.intrinsicContentSize.width + 14)
        model.frame = NSRect(
            x: 42, y: boxH - 37, width: min(cw - 88 - rw, model.intrinsicContentSize.width + 14), height: 26)
        reasoning.frame = NSRect(x: model.frame.maxX + 2, y: boxH - 37, width: rw, height: 26)
        send.frame = NSRect(x: cw - 39, y: boxH - 39, width: 30, height: 30)
        var bottom = composer.frame.minY - 7
        if !attached.isHidden {
            attached.frame = NSRect(
                x: left, y: bottom - 24, width: min(cw, attached.intrinsicContentSize.width + 16), height: 24)
            bottom -= 29
        }
        if !activity.isHidden {
            activity.frame = NSRect(x: left + 3, y: bottom - 22, width: cw - 6, height: 20)
            bottom -= 23
        }
        transcript.frame = NSRect(x: left - 12, y: 48, width: cw + 24, height: max(45, bottom - 48))
        let feedWidth = transcript.contentSize.width
        if !transcript.isHidden {
            var y: CGFloat = 0
            for view in messages { y += view.arrange(feedWidth, at: y) }
            if !signIn.isHidden {
                let minHeight: CGFloat = (feedWidth < 350 ? 117 : 102) + (signIn.guide.isHidden ? 0 : 31)
                let height = max(minHeight, transcript.contentSize.height - y)
                signIn.frame = NSRect(x: 0, y: y, width: feedWidth, height: height)
                y += height
            }
            let fh = max(transcript.contentSize.height, y)
            feed.frame = NSRect(x: 0, y: 0, width: feedWidth, height: fh)
            if shouldScroll {
                feed.scroll(NSPoint(x: 0, y: max(0, fh - transcript.contentSize.height)))
                shouldScroll = false
            }
        }
        empty.frame = transcript.frame
        let height = empty.bounds.height
        let width = empty.bounds.width
        func positionContent(_ i: Int, _ width: CGFloat, center: Bool) {
            let item = suggestionLabels[i]
            let labelWidth = min(ceil(item.name.intrinsicContentSize.width) + 8, width - 30)
            let start = center ? max(4, round((width - labelWidth - 23) / 2)) : 10
            item.icon.frame = NSRect(x: start, y: 7, width: 17, height: 18)
            item.name.frame = NSRect(x: start + 23, y: 6, width: labelWidth, height: 19)
        }
        if width >= 380 {
            let short = height < 158
            let flat = height < 107
            let top = max(1, round((height - (flat ? 67 : (short ? 103 : 150))) * 0.46))
            mark.isHidden = short
            hint.isHidden = flat
            mark.frame = NSRect(x: 0, y: top, width: width, height: 36)
            welcome.frame = NSRect(x: 0, y: top + (short ? 0 : 44), width: width, height: 24)
            hint.frame = NSRect(x: 0, y: top + (short ? 29 : 73), width: width, height: 20)
            let bw = min(158, floor((width - 34) / 3))
            let x = floor((width - bw * 3 - 14) / 2)
            for (i, b) in suggestions.enumerated() {
                b.isHidden = height < 69
                positionContent(i, bw, center: true)
                b.frame = NSRect(
                    x: x + CGFloat(i) * (bw + 7), y: top + (flat ? 32 : (short ? 62 : 111)), width: bw, height: 32)
            }
            return
        }
        let compact = height < 216
        let centerW = min(252, w - 36)
        let top = max(2, round((height - (compact ? 141 : 211)) * 0.46))
        mark.isHidden = compact
        hint.isHidden = compact
        mark.frame = NSRect(x: 0, y: top, width: w, height: 37)
        welcome.frame = NSRect(x: 0, y: top + (compact ? 0 : 45), width: w, height: 24)
        hint.frame = NSRect(x: 0, y: top + 72, width: w, height: 19)
        for (idx, b) in suggestions.enumerated() {
            let y = top + (compact ? 30 : 105) + CGFloat(idx) * 38
            b.frame = NSRect(x: round((w - centerW) / 2), y: y, width: centerW, height: 32)
            positionContent(idx, centerW, center: false)
            b.isHidden = y + 32 > height
        }
    }
    func focusPrompt() {
        if webMode { current.webPage?.present(); return }
        prepareHarness()
        requestedCodex = true
        startServer()
        if current.unread && !isHidden {
            current.unread = false
            refreshIndex()
        }
        window?.makeFirstResponder(prompt)
    }
    func textDidChange(_ notification: Notification) {
        placeholder.isHidden = !prompt.string.isEmpty
        let wasBlank = current.draft.isEmpty
        current.draft = prompt.string
        if wasBlank != current.draft.isEmpty { refreshIndex() } else { scheduleCheckpoint() }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?)
        -> Bool
    {
        if let replacementString,
            (textView.string as NSString).length - affectedCharRange.length + (replacementString as NSString).length
                > 32768
        {
            NSSound.beep()
            return false
        }
        return true
    }

    private func ready(_ chat: KitAIChat) -> Bool {
        if chat.webPage != nil { return true }
        let cfg = chat.config
        if cfg.vendor == .harness { return chat.harnessCatalog != nil }
        if cfg.vendor == .codex { return phase == .ready(.signedIn) }
        return cfg.acceptsEmptyKey || cfg.remember || knownProfiles.contains(cfg.vendor.rawValue + "|" + cfg.base)
    }
    private func refreshIndex() {
        sidebar.refresh(sessions, current, phase: phase, configured: ready)
        checkpoint()
        title.stringValue = (webMode || config.vendor == .codex ? "" : config.vendor.rawValue + "   /   ") + current.title
        title.textColor = KitAIStyle.muted
        if config.vendor == .harness {
            hint.stringValue = current.harnessError ?? (current.preparingHarness ? "正在连接本机 Harness…" : "可附加当前文件或选区")
            hint.toolTip = hint.stringValue
            return
        }
        hint.toolTip = nil
        if config.vendor == .codex, let folder = current.agentFolder {
            hint.stringValue = "Agent 正在使用本机目录 " + folder.url.lastPathComponent
            hint.toolTip = folder.url.path
        } else {
            hint.stringValue = ready(current) ? "可附加当前文件或选区" : "设置 API Key，或选择本机 Ollama"
        }
    }

    private func syncState() {
        if let approved = current.directoryModel, approved != selectedModel { discardDirectory() }
        current.draft = prompt.string
        refreshIndex()
        let busy = active != nil
        usage.isHidden = webMode || config.vendor != .codex || needsLogin
        external.isHidden = !webMode
        cog.isHidden = webMode
        check.isHidden = !webMode && config.vendor != .codex
        check.isEnabled =
            webMode
            || (accountJob == nil && !sessions.contains(where: { $0.config.vendor == .codex && $0.job != nil })
                && phase != .checking && phase != .authorizing)
        check.toolTip = webMode ? "重新加载 ChatGPT" : "重新检测 ChatGPT 登录状态"
        check.setAccessibilityLabel(check.toolTip)
        check.caption(needsLogin ? "重新检测  " : "ChatGPT 已登录  ", color: phase.color)
        signIn.isHidden = !needsLogin
        if needsLogin { signIn.update(phase, error: loginError) }
        model.isEnabled = !busy
        cog.isEnabled = !busy
        clip.isEnabled = !busy && directoryRequest == nil
        attached.isEnabled = !busy
        // A running turn owns its own immutable question. The composer is
        // always available for the next draft, including during streaming.
        prompt.isEditable = true
        suggestions.forEach { $0.isEnabled = !busy }
        let local = config.vendor == .codex
        agent.isHidden = webMode || !local
        agent.isEnabled = (!busy || current.agentFolder != nil) && !needsLogin && directoryRequest == nil && modelTest == nil
        if let folder = current.agentFolder {
            agent.normal = KitAIStyle.selected
            agent.hover = KitAIStyle.selectedHover
            agent.caption(" Agent · 开", color: KitAIStyle.success, weight: .semibold)
            agent.image = KitAIStyle.symbol("terminal.fill", 12)
            agent.toolTip = "Agent 已开启 · " + folder.url.path + "\n点击更换工作目录或关闭 Agent"
        } else {
            agent.normal = KitAIStyle.softFill
            agent.hover = KitAIStyle.softHover
            agent.caption(" Agent · 关", color: KitAIStyle.fg)
            agent.image = KitAIStyle.symbol("terminal", 12)
            agent.toolTip = needsLogin ? "登录 Codex 后可开启 Agent" : "开启 Agent · 选择本机工作目录，允许执行命令、联网、读写文件和按需审批"
        }
        agent.setAccessibilityLabel(agent.toolTip)
        let isHarness = config.vendor == .harness
        let choice = catalog.model(current.modelID)
        let name = isHarness ? (current.harnessModel?.name ?? "DeepSeek Harness") :
            local
            ? (choice?.name ?? current.modelID ?? (catalog.loading ? "正在读取模型…" : "默认模型"))
            : (config.model.isEmpty ? config.vendor.rawValue : config.model)
        let compactName = isHarness && bounds.width < 430 ? (name.components(separatedBy: " · ").first ?? name) : name
        model.caption(compactName + "  ", color: KitAIStyle.fg, size: 12, weight: .medium)
        model.toolTip = local ? "选择 Codex 模型 · " + name : current.modelName + "　切换服务商或编辑模型"
        if config.vendor == .deepSeek { model.toolTip = "选择 DeepSeek 模型 · " + name }
        if isHarness { model.toolTip = "选择 Harness 模型 · " + name }
        model.setAccessibilityLabel(model.toolTip)
        model.isEnabled = !busy && !needsLogin
        reasoning.isHidden = local ? (choice?.efforts.isEmpty ?? true) || needsLogin : config.reasoningLevels.isEmpty
        if isHarness { reasoning.isHidden = current.harnessCatalog?.efforts.isEmpty ?? true }
        reasoning.isEnabled = !busy
        let selected = selectedModel.effort.map(level) ?? "默认"
        reasoning.toolTip = "选择推理强度 · " + selected
        reasoning.setAccessibilityLabel(reasoning.toolTip)
        reasoning.caption((bounds.width < 280 ? "" : "推理 · ") + selected + "  ", color: KitAIStyle.muted)
        if isHarness {
            destination.stringValue = current.harnessError ?? (current.preparingHarness ? "正在连接本机 Harness…" : "DeepSeek Harness  ·  原生会话")
        } else if local {
            destination.stringValue =
                catalog.failure
                ?? (needsLogin
                    ? "使用 ChatGPT 账号登录本机 Codex"
                    : ("本机 Codex" + (catalog.plan.isEmpty ? "" : "  ·  " + catalog.plan.capitalized)))
        } else {
            destination.stringValue = "发送至 " + config.hostLabel
        }
        if config.vendor == .deepSeek && !deepSeekStatus.isEmpty && !busy && KitDeepSeekModel.supports(config) {
            destination.stringValue = deepSeekStatus
        } else if !busy && !current.timing.isEmpty && (!local || catalog.failure == nil) {
            destination.stringValue += "   ·   " + current.timing
        }
        destination.toolTip = "点击查看当前模型信息。回车发送，Shift + 回车换行。仅发送问题、最近几轮对话和你为本次选择的附件。"
        if isHarness { destination.toolTip = current.harnessError ?? "点击查看模型信息。当前消息和主动附加的内容会进入原生会话。" }
        if local, let folder = current.agentFolder {
            let name = folder.url.lastPathComponent
            let status = "工作区 " + name + "  ·  命令、联网、读写  ·  按需审批"
            destination.stringValue = catalog.failure ?? status
            destination.toolTip = "本机工作目录　" + folder.url.path + "\n允许执行命令、访问网络和写入工作区。额外权限须确认。点击查看模型信息。"
        }
        if directoryRequest != nil { destination.stringValue = "正在读取远程目录，等待你确认后才会附加…" }
        if modelTest != nil {
            destination.stringValue = "正在测试 " + testLabel + "　·　点击取消"
            destination.toolTip = "取消模型连接测试"
        }
        if let archiveError { showArchiveError(archiveError) }
        placeholder.stringValue = busy ? "可以先写下一条消息…" : "给 " + config.vendor.rawValue + " 发送消息"
        placeholder.isHidden = !prompt.string.isEmpty
        send.image = KitAIStyle.symbol(busy ? "stop.fill" : "arrow.up", busy ? 11 : 14, .medium)
        send.isEnabled = busy || (!needsLogin && directoryRequest == nil && !current.preparingHarness)
        send.normal = send.isEnabled ? KitAIStyle.fg : KitAIStyle.disabled
        send.toolTip = busy ? "停止生成" : (needsLogin ? "请先登录 ChatGPT" : "发送（回车）")
        send.setAccessibilityLabel(send.toolTip)
        transcript.isHidden = messages.isEmpty && !needsLogin
        empty.isHidden = !transcript.isHidden
        attached.isHidden = attachment == nil
        if let attachment {
            let label = "  \(attachment.name)  ·  " + (isHarness || local ? "当前会话  " : "仅本次  ")
            attached.attributedTitle = NSAttributedString(
                string: label,
                attributes: [.font: face(12), .foregroundColor: KitAIStyle.pale])
            attached.toolTip = "移除附件 \(attachment.name)（\(attachment.text.utf8.count) 字节）"
        }
        activity.isHidden = !busy
        activity.stringValue = "正在等待 \(config.vendor.rawValue) 回复…"
        if !current.partial.isEmpty { activity.stringValue = "正在生成…" }
        composer.isHidden = webMode
        destination.isHidden = webMode
        if webMode {
            transcript.isHidden = true
            empty.isHidden = true
            activity.isHidden = true
            attached.isHidden = true
        }
        needsLayout = true
    }

    private func notify(_ message: String, _ info: String = "") {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        a.addButton(withTitle: "好")
        styleDialog(a)
        a.runModal()
    }
    private func activate(_ chat: KitAIChat) {
        guard sessions.contains(where: { $0 === chat }) else { return }
        activationCounter += 1
        chat.lastActivation = activationCounter
        if chat !== current {
            current.webPage?.suspend()
            discardDirectory()
            prompt.unmarkText()
            current.draft = prompt.string
            current = chat
            redrawChat()
        }
        current.unread = false
        prepareHarness()
        refreshIndex()
        onExpand?()
        if let page = current.webPage {
            window?.makeFirstResponder(nil)
            page.present()
            syncState()
        } else { focusPrompt() }
    }

    private func redrawChat(restoreDraft: Bool = true) {
        messages.forEach { $0.removeFromSuperview() }
        messages.removeAll()
        // Do not rewrite an in-progress IME composition, undo stack or cursor
        // when an asynchronous reply finishes in the active chat.
        if restoreDraft {
            prompt.string = current.draft
            prompt.undoManager?.removeAllActions()
            prompt.setSelectedRange(NSRange(location: (prompt.string as NSString).length, length: 0))
            prompt.scrollRangeToVisible(prompt.selectedRange())
        }
        for (i, pair) in current.history.enumerated() {
            append(pair.prompt, current.labels.indices.contains(i) ? current.labels[i] : "你")
            let label = pair.modelLabel.isEmpty ? config.vendor.rawValue : pair.modelLabel
            let returned = pair.reportedModel.flatMap { $0 == pair.requestedModel ? nil : "  ·  返回 " + $0 }
            let details = label + "\n请求模型 ID　" + (pair.requestedModel ?? "未指定")
                + "\n服务返回　" + KitModelSelection.reported(pair.reportedModel, requested: pair.requestedModel)
            append(pair.reply, label + (returned ?? ""), answer: true, details: details)
        }
        if current.job != nil {
            append(current.pendingQuestion ?? "", current.pendingCaption ?? current.caption)
            if !current.partial.isEmpty {
                let selection = current.pendingModel ?? selectedModel
                append(current.partial, selection.label, answer: true, details: selection.detail)
            }
        }
        if let question = current.unsentQuestion { append(question, "你  ·  未完成的提问") }
        if let error = current.failure { append(error, "请求失败 · 草稿已保留", issue: true) }
        syncState()
    }

    private func explicitNewChat() {
        if webMode { openWeb(create: true) } else { newChat() }
    }

    @discardableResult private func newChat(_ desired: KitAIConfig? = nil) -> Bool {
        guard makeRoom() else { return false }
        serial += 1
        let preferred = config.vendor == .deepSeek ? store.profile(.deepSeek) : config
        let chat = KitAIChat(serial, desired ?? (preferred.base == config.base ? preferred : config))
        track(chat)
        sessions.insert(chat, at: 0)
        activate(chat)
        return true
    }

    private func makeRoom() -> Bool {
        guard sessions.count >= 12 else { return true }
        guard archive != nil, let old = sessions.filter({
            $0 !== current && $0.job == nil && !$0.preparingHarness && $0.attachment == nil && $0.webPage == nil
        }).min(by: { $0.lastActivation < $1.lastActivation }) else {
            notify("已打开 12 个对话，请先归档一个空闲对话。")
            return false
        }
        removeChat(old)
        return sessions.count < 12
    }
    private func removeChat(_ chat: KitAIChat, permanently: Bool = false) {
        guard let idx = sessions.firstIndex(where: { $0 === chat }) else { return }
        guard chat.job == nil, !chat.preparingHarness else {
            notify("请等待当前请求结束或先停止生成。")
            return
        }
        if !permanently, chat.attachment != nil {
            let box = NSAlert()
            box.messageText = "归档时将移除未发送的附件"
            box.informativeText = "对话和文字草稿会保留，重新打开后可再次添加附件。"
            box.addButton(withTitle: "取消")
            box.addButton(withTitle: "归档")
            styleDialog(box)
            guard box.runModal() == .alertSecondButtonReturn else { return }
        }
        current.draft = prompt.string
        checkpoint()
        if let archive {
            guard archiveError == nil else { notify("无法保存对话", archiveError ?? ""); return }
            do { try archive.remove(chat.number, permanently: permanently || chat.pristine) }
            catch { notify("对话仍保留在列表中", error.localizedDescription); return }
        } else if !permanently && !chat.pristine {
            notify("暂时无法归档对话", archiveError ?? "记录存储不可用。")
            return
        }
        chat.tracking = false
        chat.agentFolder = nil
        chat.conversation.onChange = nil
        chat.webPage?.onTitle = nil
        chat.webPage?.onLink = nil
        chat.requestID += 1
        chat.job?.cancel()
        chat.job = nil
        server?.discard(chat.conversation)
        if chat.config.vendor == .harness { harness?.discard(chat.harnessConversation) }
        chat.webPage?.shutdown()
        chat.webPage?.removeFromSuperview()
        sessions.remove(at: idx)
        if sessions.isEmpty {
            serial += 1
            let blank = store.selected.vendor == .harness ? KitAIVendor.codex.preset : store.selected
            let entry = KitAIChat(serial, blank)
            track(entry)
            sessions.append(entry)
        }
        if current === chat {
            let replacement = sessions[min(idx, sessions.count - 1)]
            current = replacement
            current.unread = false
            redrawChat()
            current.webPage?.present()
            prepareHarness()
        } else {
            refreshIndex()
        }
    }

    private func restoreQuestionIfNeeded(_ chat: KitAIChat) -> Bool {
        guard let question = chat.pendingQuestion else { return false }
        let hasDraft = chat === current ? (!prompt.string.isEmpty || prompt.hasMarkedText()) : !chat.draft.isEmpty
        if hasDraft {
            chat.unsentQuestion = question
            return false
        }
        chat.draft = question
        return true
    }

    private func stop() {
        current.requestID += 1
        current.job?.cancel()
        current.job = nil
        current.pendingModel = nil
        current.pendingCaption = nil
        current.partial = ""
        let restore = restoreQuestionIfNeeded(current)
        current.pendingQuestion = nil
        redrawChat(restoreDraft: restore)
        focusPrompt()
    }
    private func discardDirectory() {
        directoryRequest = nil
        if current.directoryModel != nil { attachment = nil }
    }
    private func chooseAttachment() {
        guard onRemoteDirectory != nil else { attach(); return }
        let menu = workMenu()
        menu.addItem(withTitle: "附加当前选区或文件…", action: #selector(attach), keyEquivalent: "").target = self
        menu.addItem(withTitle: "附加当前远程目录…", action: #selector(attachDirectory), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: clip.bounds.maxY + 4), in: clip)
    }
    @objc private func attachDirectory() {
        guard let load = onRemoteDirectory, active == nil, directoryRequest == nil, !webMode else { return }
        let id = UUID(), owner = current, selection = selectedModel, base = config.base
        directoryRequest = id
        syncState()
        load { [weak self, weak owner] result in
            guard let self, self.directoryRequest == id else { return }
            self.directoryRequest = nil
            self.syncState()
            guard owner === self.current, self.selectedModel == selection,
                  self.config.base == base, self.active == nil, !self.webMode else { return }
            do {
                let body = try result.get()
                guard !body.isEmpty, body.utf8.count <= KitAIProtocol.contextLimit else {
                    throw KitAIFailure("目录清单为空或超过 32 KB，未附加。")
                }
                let recipient = selection.detail + "\n连接目标　" + self.config.hostLabel
                let info = recipient + "\n\n仅发送预览中的本层目录清单。文件名可能包含敏感信息，请逐项检查。"
                    + "不会读取文件内容，也不会授权模型操作服务器。"
                    + (self.config.vendor == .harness ? "此清单将进入原生会话，Harness 可能在本机保留记录。" :
                        self.config.vendor == .codex ? "这份清单会进入当前 Codex 会话，Codex 可能在本机保留记录。" : "本轮问答不会作为后续消息的上下文再次发送。")
                let approved: Bool
                #if SFTP_TEST
                    if let confirm = self.confirmDirectoryFixture { approved = confirm(recipient, body) }
                    else { approved = self.confirmAttachment(body, info, directory: true) }
                #else
                    approved = self.confirmAttachment(body, info, directory: true)
                #endif
                guard approved, owner === self.current, self.selectedModel == selection,
                      self.config.base == base, self.active == nil, !self.webMode else { return }
                self.attachment = ("远程目录清单.txt", body)
                self.current.directoryModel = selection
                self.syncState()
                self.focusPrompt()
            } catch { self.notify("未附加远程目录", error.localizedDescription) }
        }
    }
    @objc private func attach() {
        guard let file = onContext?(), !file.text.isEmpty else {
            notify("请先打开一个文本文件或选择一段代码。")
            return
        }
        guard file.text.utf8.count <= KitAIProtocol.contextLimit else {
            notify("当前内容超过 32 KB。", "请先在编辑器中选中需要分析的部分，再点击回形针。")
            return
        }
        let name = (file.name as NSString).lastPathComponent
        let info = "\(name) · \(file.text.utf8.count) 字节\n点击发送后会提交到 \(config.hostLabel)。请先检查是否包含密钥、凭据或未公开数据。"
            + (config.vendor == .harness ? "该内容会进入原生会话，Harness 可能在本机保留记录。" :
                config.vendor == .codex ? "该内容会进入当前 Codex 会话，Codex 可能在本机保留记录。" : "")
        if confirmAttachment(file.text, info, directory: false) {
            attachment = (name, file.text)
            syncState()
            focusPrompt()
        }
    }
    private func confirmAttachment(_ body: String, _ info: String, directory: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = directory ? "将远程目录清单附加到下一条消息？" : "将这段内容附加到下一条消息？"
        alert.informativeText = info
        let preview = NSScrollView(frame: NSRect(x: 0, y: 0, width: 396, height: 136))
        let text = NSTextView(frame: preview.bounds)
        text.font = face(12)
        text.backgroundColor = KitAIStyle.field
        text.textColor = KitAIStyle.fg
        text.isEditable = false
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.string = body
        preview.hasVerticalScroller = true
        preview.documentView = text
        alert.accessoryView = preview
        alert.addButton(withTitle: directory ? "仅附加到下一次发送" : "附加")
        alert.addButton(withTitle: "取消")
        styleDialog(alert)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // A row owns a single ACP session, even after switching models or moving
    // to a different view. Never replay the local transcript into the agent.
    private func prepareHarness() {
        let chat = current
        guard chat.config.vendor == .harness, chat.harnessCatalog == nil,
              !chat.preparingHarness, chat.harnessError == nil else { return }
        if harness == nil {
            #if SFTP_TEST
                let binary = harnessFixture
            #else
                let binary = HarnessSetup.resolve(HarnessSetup.path)
            #endif
            guard let binary else {
                chat.harnessError = "未找到 dsh，请在设置中选择 DeepSeek Harness"
                syncState()
                return
            }
            let agent = HarnessServer(executable: binary)
            agent.permission = { [weak self, weak agent] key, text, respond in
                guard let self, let agent, self.harness === agent, self.window?.isVisible == true,
                      !self.isHiddenOrHasHiddenAncestor, self.current.config.vendor == .harness,
                      self.current.job != nil,
                      self.current.harnessConversation.key == key
                else { respond(false); return }
                let owner = self.current
                let request = owner.requestID
                let alert = NSAlert()
                alert.messageText = "允许 DeepSeek Harness 执行这次操作？"
                alert.informativeText = "对话　" + owner.title + "　·　请核对工具和参数"
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 154))
                scroll.hasVerticalScroller = true
                let body = NSTextView(frame: scroll.bounds)
                body.isEditable = false
                body.isVerticallyResizable = true
                body.textContainer?.widthTracksTextView = true
                body.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                body.string = text
                scroll.documentView = body
                alert.accessoryView = scroll
                alert.addButton(withTitle: "拒绝")
                alert.addButton(withTitle: "仅允许这一次")
                styleDialog(alert)
                let allowed = alert.runModal() == .alertSecondButtonReturn
                respond(allowed && self.harness === agent && self.current === owner && owner.requestID == request && owner.job != nil)
            }
            harness = agent
        }
        guard let agent = harness else { return }
        chat.preparingHarness = true
        syncState()
        agent.prepare(conversation: chat.harnessConversation) { [weak self, weak chat, weak agent] result in
            guard let self, let chat, let agent, self.harness === agent, chat.config.vendor == .harness,
                  self.sessions.contains(where: { $0 === chat }) else { return }
            chat.preparingHarness = false
            switch result {
            case .success(let options):
                chat.harnessCatalog = options
                if let id = chat.modelID, !options.models.contains(where: { $0.id == id }) {
                    chat.harnessError = "上次使用的模型不可用，请重新选择模型。"
                } else {
                    chat.modelID = chat.modelID ?? options.selectedModel
                }
                if !options.efforts.contains(chat.effort ?? "") { chat.effort = options.selectedEffort }
            case .failure(let error):
                chat.harnessError = error.localizedDescription
            }
            if self.current === chat { self.syncState() } else { self.refreshIndex() }
        }
    }
    private func updateHarnessCatalog(_ chat: KitAIChat, requestID: Int) {
        // prepare() retrieves this row's cached ACP options. A lost session
        // can never be recreated from a previously reserved conversation.
        guard let harness, chat.harnessConversation.hasStarted else { return }
        harness.prepare(conversation: chat.harnessConversation) { [weak self, weak chat, weak harness] result in
            guard let self, let chat, let harness, self.harness === harness, chat.requestID == requestID,
                  self.sessions.contains(where: { $0 === chat }) else { return }
            switch result {
            case .success(let catalog):
                chat.harnessCatalog = catalog
            case .failure(let error):
                chat.harnessCatalog = nil
                chat.harnessError = error.localizedDescription
            }
            if self.current === chat { self.syncState() } else { self.refreshIndex() }
        }
    }
    @objc private func useHarness() { choose(.harness, alwaysNew: false) }

    private func saveHarness(_ path: String) throws {
        guard HarnessSetup.resolve(path) != nil else {
            throw KitAIFailure("请先安装官方 DeepSeek Harness 或选择可执行的 dsh。")
        }
        let existing = mostRecent(.harness)
        guard existing != nil || current.pristine || sessions.count < 12 else {
            throw KitAIFailure("已打开 12 个对话，请先关闭一个再切换。")
        }
        if path != HarnessSetup.path {
            guard !sessions.contains(where: { $0.preparingHarness || $0.harnessCatalog != nil }),
                  modelTest == nil else {
                throw KitAIFailure("切换程序前请先关闭已连接的 Harness 对话并结束连接测试，以免中断已有会话。")
            }
            harness?.shutdown()
            harness = nil
            UserDefaults.standard.set(path, forKey: HarnessSetup.key)
        }
        if let existing, !existing.harnessConversation.hasStarted { existing.harnessError = nil }
        choose(.harness, alwaysNew: false)
        if current.harnessError != nil && current.harnessConversation.hasStarted {
            notify("设置已保存，请点击加号新建对话。", "原会话已不可用，未自动替换。")
        }
    }
    func showSettings() { configure(config.vendor) }
    private func configure(_ provider: KitAIVendor) {
        guard active == nil else {
            notify("请等待当前回复或先停止生成。")
            return
        }
        let saved = store.profile(.deepSeek)
        let same = config.vendor == .deepSeek && saved.base == config.base
        let settings = KitAISettings(store, selected: provider, deepSeek: deepSeekModels,
                                     activeID: same ? config.model : nil)
        let dialog = NSAlert()
        dialog.messageText = "AI 账号与模型"
        dialog.informativeText = "消息和主动附加的内容将交给所选服务商处理。服务商可能会按用量计费。"
        dialog.accessoryView = settings
        dialog.addButton(withTitle: "保存")
        dialog.addButton(withTitle: "取消")
        styleDialog(dialog)
        dialog.window.initialFirstResponder = (provider == .codex || provider == .harness) ? settings.provider : settings.key
        while dialog.runModal() == .alertFirstButtonReturn {
            do {
                let chosen = settings.candidate
                if chosen.vendor == .harness {
                    try saveHarness(settings.harnessPath)
                    break
                }
                if chosen.vendor == .codex {
                    if config.vendor != .codex && !current.pristine && sessions.count >= 12 {
                        notify("已打开 12 个对话，请先关闭一个再切换。")
                        return
                    }
                    if settings.executable != CodexSetup.path {
                        for entry in sessions { entry.agentFolder = nil }
                        UserDefaults.standard.set(settings.executable, forKey: CodexSetup.key)
                        checkCodex()
                    }
                    store.select(.codex)
                    choose(.codex, alwaysNew: false)
                    break
                }
                _ = try chosen.endpoint()
                if !settings.secret.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) {
                    throw KitAIFailure("密钥中有空格或非英文字符，请检查后重试。")
                }
                let changed = webMode || config.vendor != chosen.vendor || config.base != chosen.base
                if changed && !current.pristine && sessions.count >= 12 && mostRecent(chosen.vendor, base: chosen.base) == nil {
                    notify("已打开 12 个对话，请先关闭一个再切换。")
                    return
                }
                try store.save(chosen, key: settings.secret)
                discardDirectory()
                knownProfiles = knownProfiles.filter { !$0.hasPrefix(chosen.vendor.rawValue + "|") }
                if !settings.secret.isEmpty { knownProfiles.insert(chosen.vendor.rawValue + "|" + chosen.base) }
                for chat in sessions where chat.config.vendor == chosen.vendor {
                    chat.config.remember = chat.config.base == chosen.base && chosen.remember
                }
                if chosen.vendor == .deepSeek {
                    deepSeekTask?.cancel()
                    deepSeekTask = nil
                    deepSeekStatus = ""
                    deepSeekModels = settings.available
                }
                if changed, let existing = mostRecent(chosen.vendor, base: chosen.base) {
                    existing.config = chosen
                    activate(existing)
                } else if changed && !current.pristine {
                    newChat(chosen)
                } else {
                    if changed { current.apiEffort = nil }
                    current.config = chosen
                    syncState()
                    activate(current)
                }
                if chosen.vendor == .deepSeek && !settings.secret.isEmpty { loadDeepSeekIfNeeded() }
                break
            } catch { notify("未保存模型设置", error.localizedDescription) }
        }
    }
    private func chooseVendor(anchor: NSView? = nil) {
        let menu = vendorMenu()
        let sender = anchor ?? model
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }
    private func vendorMenu() -> NSMenu {
        let menu = workMenu()
        for (i, vendor) in KitAIVendor.allCases.enumerated() {
            let cfg = store.profile(vendor)
            let label =
                vendor == .codex
                ? "Codex   ·   ChatGPT " + phase.label
                : vendor == .harness ? "DeepSeek Harness   ·   本机"
                : vendor.rawValue + (cfg.model.isEmpty ? "" : "   ·   " + String(cfg.model.prefix(30)))
            let item = NSMenuItem(title: label, action: #selector(selectVendor(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = vendor == config.vendor ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "AI 账号与模型…", action: #selector(settingsMenu), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        addModelActions(menu)
        return menu
    }
    @objc private func settingsMenu() { showSettings() }
    @objc private func selectVendor(_ sender: NSMenuItem) {
        choose(KitAIVendor.allCases[sender.tag], alwaysNew: false)
    }
    private func choose(_ vendor: KitAIVendor, alwaysNew: Bool) {
        let target = store.profile(vendor)
        if target.model.isEmpty || target.base.isEmpty {
            configure(vendor)
            return
        }
        if !alwaysNew, let existing = mostRecent(vendor, base: target.base) {
            store.select(vendor)
            activate(existing)
            return
        }
        // Never carry a draft, message history, attachment or a running
        // request across providers or endpoints.
        if !alwaysNew && current.pristine {
            current.apiEffort = nil
            current.effort = nil
            current.modelID = nil
            current.config = target
            syncState()
            activate(current)
        } else if !newChat(target) {
            return
        }
        store.select(vendor)
        if vendor == .deepSeek { loadDeepSeekIfNeeded() }
    }

    private func append(_ text: String, _ title: String, answer: Bool = false, issue: Bool = false,
                        details: String? = nil) {
        let view = KitAIMessage(text, title: title, answer: answer, issue: issue, details: details)
        view.onInsert = { [weak self] code in self?.onInsert?(code) }
        feed.addSubview(view)
        messages.append(view)
        if messages.count > KitAIProtocol.maxExchanges * 2 {
            messages.removeFirst().removeFromSuperview()
        }
        shouldScroll = true
    }

    private func submit() {
        guard active == nil, !needsLogin, !webMode, directoryRequest == nil, !current.preparingHarness else { return }
        if config.vendor == .harness && current.harnessCatalog == nil {
            if current.harnessError == nil {
                prepareHarness()
                return
            }
            if current.harnessConversation.hasStarted {
                notify("原生会话不可用，请点击加号新建对话。", current.harnessError ?? "")
            } else { showSettings() }
            return
        }
        let question = prompt.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            focusPrompt()
            return
        }
        do {
            guard store.profile(config.vendor).base == config.base else {
                notify("此会话的服务地址已变更。", "为防止误发，旧会话暂时只供查看。如需继续，请在设置中恢复原地址 " + config.hostLabel + "。")
                return
            }
            let chat = current
            let oneTime = chat.directoryModel != nil
            if let approved = chat.directoryModel, approved != selectedModel {
                discardDirectory()
                syncState()
                throw KitAIFailure("当前模型已改变，请重新确认目录清单。")
            }
            chat.requestID += 1
            let id = chat.requestID
            let caption = chat.caption
            let started = ProcessInfo.processInfo.systemUptime
            chat.first = nil
            chat.timing = ""
            chat.partial = ""
            // The menu and catalog can change before streaming finishes.
            // Capture the exact model once and send that same ID below.
            let selection = selectedModel
            let progress: (String) -> Void = { [weak self, weak chat] text in
                guard let self, let chat, chat.requestID == id, chat.job != nil, !text.isEmpty else { return }
                let first = chat.partial.isEmpty
                if first { chat.first = ProcessInfo.processInfo.systemUptime - started }
                chat.partial = text
                self.scheduleCheckpoint()
                guard self.current === chat else { return }
                if first {
                    self.append(text, selection.label, answer: true, details: selection.detail)
                    self.activity.stringValue = "正在生成…"
                } else {
                    self.shouldScroll = self.feed.bounds.maxY - self.transcript.documentVisibleRect.maxY < 30
                    self.messages.last?.updateText(text)
                }
                self.needsLayout = true
            }
            let complete: (Result<String, Error>) -> Void = { [weak self, weak chat] result in
                guard let self, let chat, chat.requestID == id else { return }
                let reported = chat.job?.reportedModel
                chat.job = nil
                chat.pendingModel = nil
                chat.pendingCaption = nil
                chat.partial = ""
                var restore = false
                switch result {
                case .success(let text):
                    let total = ProcessInfo.processInfo.systemUptime - started
                    chat.timing =
                        (chat.first.map { String(format: "首字 %.1f 秒   ·   ", $0) } ?? "")
                        + String(format: "用时 %.1f 秒", total)
                    chat.record(KitAIExchange(prompt: question, reply: text, modelLabel: selection.label,
                                             reportedModel: reported, requestedModel: selection.id,
                                             oneTime: oneTime), caption: caption)
                    chat.attachment = nil
                    chat.unread = self.current !== chat || self.isHidden || self.webMode
                case .failure(let error):
                    chat.failure = error.localizedDescription
                    restore = self.restoreQuestionIfNeeded(chat)
                }
                chat.pendingQuestion = nil
                if chat.config.vendor == .harness { self.updateHarnessCatalog(chat, requestID: id) }
                if self.current === chat { self.redrawChat(restoreDraft: restore) } else { self.refreshIndex() }
            }
            if config.vendor == .harness {
                guard let harness, selection.id != nil, chat.harnessModel != nil else { throw KitAIFailure("请选择 Harness 提供的 DeepSeek 模型。") }
                let lines = try KitAIProtocol.messages(history: [], question: question, attachment: attachment)
                chat.job = harness.send(prompt: lines.last?["content"] ?? question, model: selection.id,
                                        effort: selection.effort, conversation: chat.harnessConversation,
                                        progress: progress, complete: complete)
            } else if config.vendor == .codex {
                guard let codex else { return }
                startServer()
                if let workspace = chat.agentFolder, !workspace.current {
                    chat.agentFolder = nil
                    syncState()
                    throw KitAIFailure("工作目录已移动、替换或无法写入。请重新选择 Agent 工作目录，消息尚未发送。")
                }
                if let server {
                    // Codex owns the conversation history. Send only the
                    // current input, including an explicitly approved snapshot.
                    let lines = try KitAIProtocol.messages(history: [], question: question, attachment: attachment)
                    chat.job = server.send(
                        prompt: lines.last?["content"] ?? question, model: selection.id, effort: selection.effort,
                        conversation: chat.conversation, workspace: chat.agentFolder?.url,
                        progress: progress, complete: complete)
                } else {
                    guard chat.agentFolder == nil, !(codex is LocalCodex) else { throw KitAIFailure("本机 Codex 服务不可用，请重新检测登录状态。") }
                    chat.job = try codex.send(
                        history: chat.history, question: question, attachment: attachment, complete: complete)
                }
            } else {
                let key = try store.token(for: config)
                if key.isEmpty && !config.acceptsEmptyKey {
                    showSettings()
                    return
                }
                let req = try KitAIProtocol.request(
                    config: config, token: key, history: chat.history, question: question, attachment: attachment,
                    stream: true, effort: selection.effort)
                if chat.tracking {
                    chat.apiIdentity = try ChatIdentity.binding(config, key: key, previous: chat.apiIdentity)
                }
                let job = KitAITransfer(vendor: config.vendor, progress: progress, complete: complete)
                chat.job = job
                job.start(req)
            }
            chat.pendingModel = selection
            chat.pendingCaption = caption
            // Consume directory consent as soon as the request is handed to
            // the transport, including on cancellation or a failed response.
            attachment = nil
            chat.pendingQuestion = question
            chat.unsentQuestion = nil
            chat.failure = nil
            if chat.topic.isEmpty {
                chat.topic = String(question.prefix(60)).split(whereSeparator: { $0.isWhitespace }).joined(
                    separator: " ")
            }
            chat.draft = ""
            redrawChat()
            focusPrompt()
        } catch { notify("暂时无法发送", error.localizedDescription) }
    }
}

extension AssistantPanel {
    fileprivate func openWeb(create: Bool = false) {
        if !create, let previous = sessions.filter({ $0.webPage != nil }).max(by: { $0.lastActivation < $1.lastActivation }) {
            activate(previous)
            return
        }
        guard makeRoom() else { return }
        serial += 1
        let entry = KitAIChat(serial, KitAIConfig(vendor: .openAI, base: "https://chatgpt.com", model: "ChatGPT", remember: false))
        entry.topic = "ChatGPT " + String(serial)
        attachWeb(entry, link: nil)
        track(entry)
        sessions.insert(entry, at: 0)
        activate(entry)
    }
    private func attachWeb(_ entry: KitAIChat, link: String?) {
        let web = ChatGPTView()
        entry.webPage = web
        web.restoreLink(link)
        web.onLink = { [weak self] in self?.checkpoint() }
        web.onTitle = { [weak self, weak entry] title in
            guard let self, let entry else { return }
            entry.topic = title
            self.refreshIndex()
        }
        web.suspend()
        addSubview(web)
    }

    fileprivate func startServer() {
        guard !webMode, phase == .ready(.signedIn), config.vendor == .codex,
            let program = (codex as? LocalCodex)?.executable, server == nil
        else { return }
        let client = CodexServer(executable: program)
        server = client
        client.onApproval = { [weak self, weak client] request, reply in
            guard let self, let client, self.server === client else { reply(false); return }
            self.reviewApproval(request, server: client, reply: reply)
        }
        client.onCatalog = { [weak self, weak client] value in
            guard let self, let client, client === self.server else { return }
            self.catalog = value
            self.syncState()
            if self.usagePanel.isShown { self.populateUsage() }
        }
        client.refresh()
    }
    fileprivate func headerLayout(_ width: CGFloat) {
        let w = width
        let compact = w < 492
        let short = w < 504
        let buttonWidth: CGFloat = compact ? (w < 260 ? 22 : 32) : 95
        switcher.frame = NSRect(x: 10, y: 7, width: buttonWidth * 3 + 6, height: 34)
        for (i, b) in [webButton, codexButton, harnessButton].enumerated() {
            let chosen = i == 0 ? webMode : (!webMode && config.vendor == (i == 1 ? .codex : .harness))
            b.frame = NSRect(x: 3 + CGFloat(i) * buttonWidth, y: 3, width: buttonWidth, height: 28)
            b.layer?.cornerRadius = 14
            b.normal = chosen ? KitAIStyle.switchActive : .clear
            b.hover = KitAIStyle.switchHover
            b.caption(
                [" ChatGPT", " Codex", " Harness"][i], color: chosen ? KitAIStyle.fg : KitAIStyle.muted, size: 12,
                weight: .medium)
            b.imagePosition = compact ? .imageOnly : .imageLeading
        }
        var x = w - 9
        for b in [close, cog, plus, external, check, usage] {
            if b.isHidden { continue }
            b.imagePosition = b === usage && !short ? .imageLeading : .imageOnly
            let bw: CGFloat = (b === usage && !short) ? 72 : w < 240 ? 23 : 28
            x -= bw
            b.frame = NSRect(x: x, y: 10, width: bw, height: 28)
            x -= w < 360 ? 1 : 5
        }
        let left = switcher.frame.maxX + 12
        title.frame = NSRect(x: left, y: 14, width: max(0, x - left - 8), height: 20)
        title.isHidden = webMode || x - left < 145
        separator.frame = NSRect(x: 0, y: 47, width: w, height: 1)
        current.webPage?.frame = NSRect(x: 0, y: 48, width: bounds.width, height: max(0, bounds.height - 48))
    }
    fileprivate func showPicker(_ anchor: KitAIButton) {
        let isModel = anchor === model
        if isModel && config.vendor == .deepSeek { loadDeepSeekIfNeeded() }
        let menu = pickerMenu(models: isModel)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
    }
    private func loadDeepSeekIfNeeded() {
        guard deepSeekTask == nil, deepSeekModels.isEmpty, deepSeekStatus.isEmpty,
              ready(current), KitDeepSeekModel.supports(config) else { return }
        reloadDeepSeek()
    }
    @objc private func reloadDeepSeek() {
        guard config.vendor == .deepSeek, deepSeekTask == nil else { return }
        do {
            let request = try KitDeepSeekModel.request(config, token: store.token(for: config))
            let task = KitAITransfer(models: { [weak self] result in
                guard let self else { return }
                self.deepSeekTask = nil
                switch result {
                case .success(let models):
                    self.deepSeekModels = models
                    self.deepSeekStatus = "已刷新 \(models.count) 个模型，点击模型名称选择"
                case .failure(let error): self.deepSeekStatus = error.localizedDescription
                }
                if self.config.vendor == .deepSeek { self.syncState() }
            })
            deepSeekTask = task
            deepSeekStatus = "正在读取 DeepSeek 模型…"
            task.start(request)
        } catch { deepSeekStatus = error.localizedDescription }
        syncState()
    }
    private func deepSeekMenu() -> NSMenu {
        let menu = workMenu()
        let official = KitDeepSeekModel.supports(config)
        for entry in KitDeepSeekModel.choices(official ? deepSeekModels : [], current: config.model) {
            let item = NSMenuItem(title: entry.label, action: #selector(setDeepSeekModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            item.state = entry.id == config.model ? .on : .off
            item.toolTip = entry.id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if official {
            let label = deepSeekTask == nil ? "刷新 DeepSeek 模型" : "正在读取模型…"
            let reload = menu.addItem(withTitle: label, action: deepSeekTask == nil ? #selector(reloadDeepSeek) : nil,
                                      keyEquivalent: "")
            reload.target = self
        }
        menu.addItem(withTitle: "使用本机 DeepSeek Harness", action: #selector(useHarness), keyEquivalent: "").target = self
        menu.addItem(withTitle: "手动填写模型 ID 或设置密钥…",
                     action: #selector(settingsMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "其他服务商…", action: #selector(chooseAnother), keyEquivalent: "").target = self
        addModelActions(menu)
        return menu
    }
    @objc private func setDeepSeekModel(_ sender: NSMenuItem) {
        guard config.vendor == .deepSeek, active == nil, let id = sender.representedObject as? String else { return }
        do {
            current.config = try store.selectDeepSeekModel(id, for: config)
            if deepSeekTask == nil { deepSeekStatus = "" }
            syncState()
        } catch { notify("无法切换模型", error.localizedDescription) }
    }
    fileprivate func pickerMenu(models: Bool) -> NSMenu {
        if models && config.vendor == .deepSeek { return deepSeekMenu() }
        if models && config.vendor != .codex && config.vendor != .harness { return vendorMenu() }
        let menu = workMenu()
        let choices = catalog.model(current.modelID)
        func add(_ label: String, _ value: String?, _ selected: Bool) {
            let item = NSMenuItem(
                title: label, action: models ? #selector(setModel(_:)) : #selector(setEffort(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = value
            item.state = selected ? .on : .off
            menu.addItem(item)
        }
        if config.vendor == .harness {
            if models {
                for option in current.harnessCatalog?.models ?? [] {
                    add(option.name, option.id, current.modelID == option.id)
                    menu.items.last?.toolTip = option.id
                }
                if menu.items.isEmpty {
                    let label = current.preparingHarness ? "正在读取模型…" : (current.harnessError ?? "模型列表不可用")
                    menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
                }
                menu.addItem(.separator())
                menu.addItem(withTitle: "设置 DeepSeek Harness…", action: #selector(settingsMenu), keyEquivalent: "").target = self
                menu.addItem(withTitle: "其他服务商…", action: #selector(chooseAnother), keyEquivalent: "").target = self
                addModelActions(menu)
            } else {
                for effort in current.harnessCatalog?.efforts ?? [] { add(level(effort), effort, current.effort == effort) }
            }
        } else if models {
            let defaultName = catalog.model(nil).map { " · " + $0.name } ?? ""
            add("默认模型" + defaultName, nil, current.modelID == nil)
            for entry in catalog.models {
                add(entry.name, entry.id, entry.id == current.modelID)
                menu.items.last?.toolTip = entry.id
            }
            if catalog.models.isEmpty {
                menu.addItem(withTitle: catalog.loading ? "正在读取模型…" : "模型列表暂不可用", action: nil, keyEquivalent: "")
            }
            menu.addItem(.separator())
            let reload = NSMenuItem(title: "刷新模型和用量", action: #selector(refreshCatalog), keyEquivalent: "")
            reload.target = self
            menu.addItem(reload)
            let vendors = NSMenuItem(title: "其他服务商…", action: #selector(chooseAnother), keyEquivalent: "")
            vendors.target = self
            menu.addItem(vendors)
            addModelActions(menu)
        } else if config.vendor != .codex {
            add("服务默认", nil, selectedModel.effort == nil)
            for entry in config.reasoningLevels { add(level(entry), entry, selectedModel.effort == entry) }
            menu.addItem(.separator())
            menu.addItem(withTitle: "提高强度可能增加耗时和费用", action: nil, keyEquivalent: "")
        } else {
            add("默认强度" + (choices?.defaultEffort.map { " · " + level($0) } ?? ""), nil, current.effort == nil)
            for entry in choices?.efforts ?? [] { add(level(entry), entry, current.effort == entry) }
        }
        return menu
    }
    private var selectedModel: KitModelSelection {
        if config.vendor == .harness {
            return KitModelSelection(vendor: .harness, name: current.harnessModel?.name ?? "选择模型",
                                     id: current.modelID, effort: current.effort)
        }
        if config.vendor == .codex {
            let choice = catalog.model(current.modelID)
            return KitModelSelection(vendor: .codex, name: choice?.name ?? current.modelID ?? "默认模型",
                                     id: current.modelID ?? choice?.id,
                                     effort: current.effort ?? choice?.defaultEffort)
        }
        let id = config.model
        let name = config.vendor == .deepSeek && KitDeepSeekModel.supports(config)
            ? deepSeekModels.first(where: { $0.id == id })?.name : nil
        let effort = current.apiEffort.flatMap { config.reasoningLevels.contains($0) ? $0 : nil }
        return KitModelSelection(vendor: config.vendor, name: name ?? id, id: id, effort: effort)
    }
    private var modelInformation: String {
        let selected = selectedModel
        var content = "当前选择　" + selected.detail + "\n连接目标　" + config.hostLabel
        if config.vendor == .codex {
            content += "\n会话　Codex 原生对话 · " + (current.conversation.hasStarted ? "已申请绑定" : "首次发送时创建")
            if let folder = current.agentFolder {
                content += "\nAgent 工作目录　" + folder.url.path
                content += "\n命令执行　开启\n网络访问　开启\n文件系统　工作区可读写\n权限审批　按需申请，仅本次允许"
            } else {
                content += "\n当前为聊天模式。点击输入框下方的 Agent 选择工作目录。"
            }
        } else if config.vendor == .harness {
            content += "\n会话　" + (current.harnessError ?? (current.harnessCatalog == nil ? "正在建立原生会话" : "DeepSeek Harness 原生会话"))
            content += "\n模型和推理强度由 dsh 提供。每轮只提交当前问题和确认的附件。"
            content += "\n模型路由前缀区分账号与 API Key。配置已确认时，服务仍可能不返回实际推理模型 ID。"
        } else {
            content += "\n会话　独立 API 对话 · 本地保留 \(current.history.count) 轮"
            if current.omitted { content += "（较早内容可在历史对话中查看）" }
        }
        if let last = current.history.last {
            content += "\n\n上次成功回复　" + last.modelLabel + "\n当时请求的 ID　" + (last.requestedModel ?? "未指定")
            content += "\n服务返回　" + KitModelSelection.reported(last.reportedModel, requested: last.requestedModel)
        } else {
            content += "\n\n此对话还没有成功回复。登录或读取模型列表只能确认账号状态或模型目录。"
        }
        content += "\n\n模型名称和 ID 可能是服务别名，无法据此确认后台权重版本。可在模型菜单中单独测试当前连接。"
        return content
    }
    private func addModelActions(_ menu: NSMenu) {
        guard !webMode else { return }
        menu.addItem(.separator())
        if config.vendor == .codex {
            menu.addItem(withTitle: current.agentFolder == nil ? "开启 Agent…" : "管理 Agent 权限…",
                         action: #selector(agentActions), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "查看当前模型信息…", action: #selector(showModelInfo), keyEquivalent: "").target = self
        if !config.reasoningLevels.isEmpty || (config.vendor == .harness && current.harnessCatalog?.efforts.isEmpty == false) {
            let item = menu.addItem(withTitle: "推理强度 · " + (selectedModel.effort.map(level) ?? "默认"),
                                    action: nil, keyEquivalent: "")
            item.submenu = pickerMenu(models: false)
        }
        let title = modelTest == nil ? "测试当前模型连接…" : "取消模型连接测试"
        menu.addItem(withTitle: title, action: #selector(confirmModelTest), keyEquivalent: "").target = self
    }
    @objc private func statusClicked() {
        if modelTest != nil { cancelModelTest() } else { showModelInfo() }
    }
    @objc private func showModelInfo() { notify("当前模型信息", modelInformation) }
    @objc private func confirmModelTest() {
        if modelTest != nil { cancelModelTest(); return }
        let selection = selectedModel, endpoint = config.base
        let alert = NSAlert()
        alert.messageText = "测试当前模型连接？"
        alert.informativeText = selection.detail + "\n连接目标　" + config.hostLabel
            + "\n\n将单独发送一道随机算式和校验前缀，请模型返回计算结果。不会附带对话记录、草稿或文件。测试会使用模型额度，可能产生费用。"
        alert.addButton(withTitle: "开始测试")
        alert.addButton(withTitle: "取消")
        styleDialog(alert)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard selection == selectedModel, endpoint == config.base else {
            notify("模型或服务地址已改变，请重新确认。")
            return
        }
        startModelTest { [weak self] title, detail in self?.notify(title, detail) }
    }
    private func cancelModelTest() {
        testID = nil
        modelTest?.cancel()
        modelTest = nil
        syncState()
    }
    // An explicit, independent inference. Never touch submit(), the draft,
    // attachments, the chat request ID, or the user's message history.
    private func startModelTest(_ present: @escaping (String, String) -> Void) {
        guard modelTest == nil, !webMode else { return }
        let selection = selectedModel
        let target = config.hostLabel
        let id = UUID()
        // Keep the computed answer out of the prompt, including the nonce.
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let marker = "RI-" + String((0..<20).map { _ in letters.randomElement()! })
        let a = Int.random(in: 10...99), b = Int.random(in: 10...99), c = Int.random(in: 10...99)
        let challenge = "(\(a) × \(b)) + \(c)"
        let expected = marker + ":" + String(a * b + c)
        let question = "请计算下一行算式。只返回末行的校验前缀、半角冒号和十进制整数结果，不要空格、解释或代码块。\n"
            + challenge + "\n" + marker
        let started = ProcessInfo.processInfo.systemUptime
        testID = id
        testLabel = selection.name
        let done: (Result<String, Error>) -> Void = { [weak self] result in
            guard let self, self.testID == id else { return }
            let reported = self.modelTest?.reportedModel
            self.testID = nil
            self.modelTest = nil
            self.syncState()
            let seconds = ProcessInfo.processInfo.systemUptime - started
            var detail = selection.detail + "\n连接目标　" + target + String(format: "\n用时　%.2f 秒", seconds)
            switch result {
            case .failure(let error):
                present("模型连接测试失败", detail + "\n\n" + error.localizedDescription)
            case .success(let response):
                let reply = response.trimmingCharacters(in: .whitespacesAndNewlines)
                let match = reply == expected
                detail += "\n服务返回　" + KitModelSelection.reported(reported, requested: selection.id)
                detail += "\n\n随机算式　" + challenge + "\n预期回复　" + expected
                detail += "\n实际回复　" + String(reply.prefix(256)) + (reply.count > 256 ? "…" : "")
                detail += "\n\n本次测试只检查请求和回复，不评估模型智力。服务返回的 ID 无法独立证明后台使用的模型版本。"
                let title: String
                if !match { title = "服务已回复，校验结果未完全匹配" }
                else if reported == nil { title = "校验结果匹配，服务未提供模型 ID" }
                else if selection.id == nil { title = "校验结果匹配，服务选择了默认模型" }
                else if reported != selection.id { title = "校验结果匹配，返回的模型 ID 与请求不同" }
                else { title = "校验结果与模型 ID 均匹配" }
                present(title, detail)
            }
        }
        do {
            guard store.profile(config.vendor).base == config.base else {
                throw KitAIFailure("此对话的服务地址已变化。请核对当前模型设置后再测试。")
            }
            if config.vendor == .harness {
                guard let harness, selection.id != nil, current.harnessModel != nil else { throw KitAIFailure("请先连接本机 Harness 并选择模型。") }
                modelTest = harness.send(prompt: question, model: selection.id, effort: selection.effort,
                                         conversation: nil, progress: { _ in }, complete: done)
            } else if config.vendor == .codex {
                guard !needsLogin, let codex else { throw KitAIFailure("请先登录本机 Codex。") }
                startServer()
                if let server {
                    modelTest = server.send(prompt: question, model: selection.id, effort: selection.effort,
                                            progress: { _ in }, complete: done)
                } else {
                    guard !(codex is LocalCodex) else { throw KitAIFailure("本机 Codex 服务不可用，请重新检测登录状态。") }
                    modelTest = try codex.send(history: [], question: question, attachment: nil, complete: done)
                }
            } else {
                let request = try KitAIProtocol.request(config: config, token: store.token(for: config),
                                                        history: [], question: question, attachment: nil, stream: true, effort: selection.effort)
                let job = KitAITransfer(vendor: config.vendor, complete: done)
                modelTest = job
                job.start(request)
            }
            syncState()
        } catch { done(.failure(error)) }
    }
    fileprivate func level(_ id: String) -> String {
        ["off": "关闭", "none": "关闭", "minimal": "最低", "low": "低", "medium": "中", "high": "高", "xhigh": "极高", "max": "最高"][id]
            ?? id
    }
    @objc fileprivate func setModel(_ sender: NSMenuItem) {
        guard active == nil else { return }
        let next = sender.representedObject as? String
        guard next != current.modelID else { return }
        if config.vendor == .harness {
            guard current.harnessCatalog?.models.contains(where: { $0.id == next }) == true else { return }
            current.modelID = next
            current.harnessError = nil
            syncState()
            return
        }
        if let effort = current.effort, let choice = catalog.model(next), !choice.efforts.contains(effort) {
            let alert = NSAlert()
            alert.messageText = "新模型不支持当前推理强度"
            alert.informativeText = "切换到 " + choice.name + " 后，将从「" + level(effort) + "」改为模型默认强度。"
            alert.addButton(withTitle: "切换并使用默认强度")
            alert.addButton(withTitle: "取消")
            styleDialog(alert)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            current.effort = nil
        }
        current.modelID = next
        syncState()
    }
    @objc fileprivate func setEffort(_ sender: NSMenuItem) {
        guard active == nil else { return }
        let effort = sender.representedObject as? String
        if config.vendor == .harness {
            guard let effort, current.harnessCatalog?.efforts.contains(effort) == true else { return }
            current.effort = effort
        } else if config.vendor == .codex {
            current.effort = effort
        } else {
            guard effort == nil || config.reasoningLevels.contains(effort!) else { return }
            current.apiEffort = effort
        }
        syncState()
    }
    @objc fileprivate func chooseAnother() { chooseVendor() }
    @objc fileprivate func refreshCatalog() {
        if let server { server.refresh() } else { startServer() }
    }
    fileprivate func openUsage() {
        if usagePanel.isShown {
            usagePanel.performClose(nil)
            return
        }
        usagePanel.behavior = .transient
        usagePanel.animates = false
        usagePanel.contentViewController = NSViewController()
        populateUsage()
        usagePanel.show(relativeTo: usage.bounds, of: usage, preferredEdge: .maxY)
        if !catalog.loading { refreshCatalog() }
    }
    fileprivate func populateUsage() {
        let box = KitAIView(KitAIStyle.usagePanel)
        func label(
            _ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ size: CGFloat = 12,
            _ color: NSColor = KitAIStyle.fg, trailing: Bool = false
        ) {
            let v = KitAIStyle.label(text, size, color, size > 13 ? .medium : .regular)
            v.frame = NSRect(x: x, y: y, width: w, height: 20)
            v.toolTip = text
            if trailing { v.alignment = .right }
            box.addSubview(v)
        }
        let muted = KitAIStyle.muted
        let plan = catalog.plan.isEmpty ? "" : "  ·  " + catalog.plan.capitalized
        label("Codex 用量" + plan, 17, 16, 233, 15)
        let refresh = KitAIButton("arrow.clockwise", "刷新模型和用量")
        refresh.handler = { [weak self] in self?.refreshCatalog() }
        refresh.isEnabled = !catalog.loading
        refresh.frame = NSRect(x: 253, y: 11, width: 30, height: 30)
        box.addSubview(refresh)
        var y: CGFloat = 52
        if catalog.limits.isEmpty {
            let text = catalog.loading ? "正在读取用量…" : "账号暂未返回用量数据"
            label(catalog.failure ?? text, 17, y, 264, 12, muted)
            y += 35
        }
        for limit in catalog.limits {
            let window =
                limit.minutes.map { n -> String in
                    if n % 1440 == 0 { return String(n / 1440) + " 天" }
                    if n % 60 == 0 { return String(n / 60) + " 小时" }
                    return String(n) + " 分钟"
                } ?? "当前周期"
            label(window + "额度", 17, y, 143, 13)
            label("已用 " + String(limit.used) + "%", 165, y, 115, 13, KitAIStyle.fg, trailing: true)
            let track = KitAIView(KitAIStyle.usageTrack, 3)
            track.frame = NSRect(x: 18, y: y + 25, width: 260, height: 6)
            box.addSubview(track)
            let fill = KitAIView(limit.used >= 90 ? KitAIStyle.usageWarning : KitAIStyle.usageNormal, 3)
            fill.frame = NSRect(x: 0, y: 0, width: 2.6 * CGFloat(limit.used), height: 6)
            track.addSubview(fill)
            if let reset = limit.reset {
                let time = DateFormatter()
                time.dateFormat = "M 月 d 日 HH:mm"
                label(time.string(from: reset) + " 重置", 17, y + 39, 260, 12, muted)
            }
            y += limit.reset == nil ? 48 : 74
        }
        if let n = catalog.tokens {
            label("上次请求", 17, y, 102, 12, muted)
            label(n.formatted() + " tokens", 122, y, 158, 12, KitAIStyle.fg, trailing: true)
            y += 27
        }
        if let date = catalog.updated {
            label(
                catalog.loading ? "正在更新…" : "更新于 " + date.formatted(date: .omitted, time: .standard), 17, y, 263,
                11, muted)
            y += 25
        }
        box.frame = NSRect(x: 0, y: 0, width: 296, height: y + 12)
        usagePanel.contentViewController?.view = box
        usagePanel.contentSize = box.frame.size
    }
    #if SFTP_TEST
        var harnessTestReplies: [String] { current.history.map(\.reply) }
        func previewCatalog(_ data: CodexCatalog) {
            catalog = data
            syncState()
        }
        func previewMenu(_ models: Bool) -> NSMenu { pickerMenu(models: models) }
        var previewModelInformation: String { modelInformation }
        func previewModelTest(_ callback: @escaping (String, String) -> Void) { startModelTest(callback) }
        func previewAttachDirectory() { attachDirectory() }
        var previewAttachment: String? { attachment?.text }
        func previewUsage() -> NSView {
            usagePanel.contentViewController = NSViewController()
            populateUsage()
            return usagePanel.contentViewController!.view
        }
    #endif
}

extension AssistantPanel {
    private func track(_ chat: KitAIChat) {
        guard archive != nil else { return }
        chat.tracking = true
        chat.conversation.onChange = { [weak self] in self?.checkpoint() }
    }

    private func readChat(_ state: ChatState, from history: ChatHistory) throws -> KitAIChat {
        let chat = KitAIChat(state.number, state.config)
        let saved = store.profile(state.config.vendor)
        chat.config.remember = saved.base == state.config.base && saved.remember
        chat.topic = state.topic
        chat.draft = state.draft
        chat.unsentQuestion = state.unsent
        chat.apiIdentity = state.apiIdentity
        chat.apiEffort = state.apiEffort
        chat.modelID = state.modelID
        chat.effort = state.effort
        chat.lastActivation = state.activation
        chat.unread = state.unread
        chat.total = state.total
        let started = state.total > 0 || state.pending != nil
        if state.config.vendor == .codex {
            chat.conversation.restore(state.codex ?? (started ? "invalid" : nil))
        } else if state.config.vendor == .harness {
            chat.harnessConversation = HarnessConversation(persisted: state.harness ?? (started ? "missing" : nil))
        }
        let turns = try history.page(chat.number, through: state.total)
        for t in turns { chat.cache(t.exchange, caption: t.caption) }
        chat.omitted = turns.count < state.total
        // Record an interrupted turn once, in the same transaction that clears
        // the pending field. It is display-only and never replayed to an API.
        if let question = state.pending {
            chat.tracking = true
            let pair = KitAIExchange(prompt: question, reply: state.partial ?? "回复未完成，未自动重发。",
                                     modelLabel: "上次回复中断", oneTime: true)
            chat.record(pair, caption: "你")
            if chat.draft.isEmpty { chat.draft = question }
        }
        return chat
    }

    @discardableResult private func restoreHistory(_ directory: URL?) -> Bool {
        do {
            #if SFTP_TEST
                guard let directory else { return false }
            #else
                let directory = try directory ?? ChatHistory.location()
            #endif
            let history = try ChatHistory(directory)
            let entries = try history.load()
            let chats = try entries.map { try readChat($0.state, from: history) }
            let maximum = try history.maxID()
            guard maximum < Int.max, chats.count <= 12 else { throw KitAIFailure("无法识别对话记录。") }
            archive = history
            if !chats.isEmpty {
                sessions = chats
                serial = maximum
                current = chats[entries.firstIndex { $0.selected } ?? 0]
                for (i, e) in entries.enumerated() where e.state.web {
                    attachWeb(chats[i], link: e.state.link)
                }
            } else if maximum > 0 {
                serial = maximum + 1
                current = KitAIChat(serial, store.selected)
                sessions = [current]
            }
            activationCounter = sessions.map(\.lastActivation).max() ?? 0
            sessions.forEach(track)
            redrawChat()
            return !chats.isEmpty
        } catch {
            showArchiveError(error.localizedDescription)
            return false
        }
    }

    private func showArchiveError(_ message: String) {
        archiveError = message
        sidebar.tips.stringValue = "历史记录未保存 · 点击时钟查看"
        sidebar.tips.toolTip = message
        sidebar.past.contentTintColor = .systemOrange
        sidebar.past.toolTip = "历史记录未保存 · " + message
        destination.stringValue = "对话未保存 · " + message
        destination.toolTip = message
    }

    private func scheduleCheckpoint() {
        guard archive != nil, scheduledSave == nil, !closing else { return }
        let item = DispatchWorkItem { [weak self] in self?.checkpoint() }
        scheduledSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func checkpoint() {
        scheduledSave?.cancel()
        scheduledSave = nil
        guard !closing, let archive else {
            if let archiveError { showArchiveError(archiveError) }
            return
        }
        do {
            let changes = sessions.enumerated().map { i, c in
                ChatHistory.Change(entry: .init(state: c.state, position: i, selected: current === c), turns: c.writes)
            }
            try archive.save(changes)
            for c in sessions { c.writes.removeAll() }
            if archiveError != nil {
                archiveError = nil
                sidebar.past.toolTip = "历史对话与归档"
                sidebar.past.contentTintColor = KitAIStyle.pale
            }
        } catch { showArchiveError(error.localizedDescription) }
    }

    private func showHistory() {
        checkpoint()
        if let archiveError { notify("本机对话记录暂不可用", archiveError); return }
        guard let archive else { return }
        do {
            let menu = NSMenu()
            if !webMode && current.total > 0 {
                menu.addItem(withTitle: "查看当前对话的全部记录…", action: #selector(viewTranscript), keyEquivalent: "").target = self
            }
            if !current.pristine {
                menu.addItem(withTitle: "归档当前对话", action: #selector(archiveActive), keyEquivalent: "").target = self
                menu.addItem(withTitle: "删除当前对话的本地记录…", action: #selector(deleteActive), keyEquivalent: "").target = self
            }
            let saved = try archive.archived()
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(withTitle: saved.isEmpty ? "暂无归档对话" : "已归档 · 点击恢复", action: nil, keyEquivalent: "")
            for (number, title) in saved {
                let item = menu.addItem(withTitle: title, action: #selector(reopen(_:)), keyEquivalent: "")
                item.target = self
                item.tag = number
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sidebar.past.bounds.maxY), in: sidebar.past)
        } catch { notify("无法读取归档对话", error.localizedDescription) }
    }
    @objc private func archiveActive() { removeChat(current) }
    @objc private func deleteActive() {
        let chat = current
        let box = NSAlert()
        box.messageText = "删除“" + chat.title + "”的本地记录？"
        box.informativeText = "将永久移除 RepublicIDE 中的消息、草稿和会话关联。服务商、Codex 或 Harness 另存的记录不受影响。"
        box.addButton(withTitle: "取消")
        box.addButton(withTitle: "删除本地记录")
        styleDialog(box)
        if box.runModal() == .alertSecondButtonReturn { removeChat(chat, permanently: true) }
    }
    @objc private func reopen(_ sender: NSMenuItem) { reopenChat(sender.tag) }
    private func reopenChat(_ id: Int) {
        guard let archive else { return }
        do {
            guard let entry = try archive.load(id).first, entry.position < 0 else { return }
            let chat = try readChat(entry.state, from: archive)
            guard makeRoom() else { return }
            if entry.state.web { attachWeb(chat, link: entry.state.link) }
            track(chat)
            sessions.insert(chat, at: 0)
            activate(chat)
        } catch { notify("无法恢复对话", error.localizedDescription) }
    }
    @objc private func viewTranscript() {
        guard let archive else { return }
        let chat = current
        var through = chat.total
        var later = [Int]()
        do {
            while through > 0 {
                let page = try archive.page(chat.number, through: through, limit: 30)
                let first = through - page.count + 1
                let dialog = NSAlert()
                dialog.messageText = chat.title
                dialog.informativeText = "第 \(first)–\(through) 轮，共 \(chat.total) 轮"
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 580, height: 390))
                scroll.hasVerticalScroller = true
                let text = NSTextView(frame: scroll.bounds)
                text.isEditable = false
                text.isSelectable = true
                text.isVerticallyResizable = true
                text.textContainer?.widthTracksTextView = true
                text.textContainerInset = NSSize(width: 10, height: 10)
                text.font = NSFont.systemFont(ofSize: 13)
                text.string = page.map { t in
                    "\(t.caption)\n\(t.exchange.prompt)\n\n\(t.exchange.modelLabel)\n\(t.exchange.reply)"
                }.joined(separator: "\n\n────────────\n\n")
                scroll.documentView = text
                dialog.accessoryView = scroll
                dialog.addButton(withTitle: "完成")
                dialog.addButton(withTitle: "更早").isEnabled = first > 1
                dialog.addButton(withTitle: "较新").isEnabled = !later.isEmpty
                styleDialog(dialog)
                switch dialog.runModal() {
                case .alertSecondButtonReturn where first > 1: later.append(through); through = first - 1
                case .alertThirdButtonReturn where !later.isEmpty: through = later.removeLast()
                default: return
                }
            }
        } catch { notify("无法读取历史消息", error.localizedDescription) }
    }

    #if SFTP_TEST
        var testHistory: [ChatState] { sessions.map(\.state) }
        var testCurrent: ChatState { current.state }
        var testPrompt: NSTextView { prompt }
        func testRestore(_ id: Int) { reopenChat(id) }
        func testActivate(_ id: Int) { activate(sessions.first { $0.number == id }!) }
        func testRemove(_ delete: Bool) { removeChat(current, permanently: delete) }
        func testAppend(_ turn: KitAIExchange) { current.record(turn, caption: "你") }
        func testNew() { explicitNewChat() }
    #endif
}

extension AssistantPanel {
    @objc private func agentActions() {
        guard !closing, !webMode, config.vendor == .codex, !needsLogin, directoryRequest == nil,
              modelTest == nil else { return }
        guard let folder = current.agentFolder else { chooseAgentFolder(); return }
        let menu = NSMenu()
        let path = menu.addItem(withTitle: folder.url.path, action: nil, keyEquivalent: "")
        path.toolTip = path.title
        menu.addItem(withTitle: "命令执行、联网、工作区读写已开启", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "额外权限按需审批", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        if active == nil {
            menu.addItem(withTitle: "更换工作目录…", action: #selector(chooseAgentFolder), keyEquivalent: "").target = self
        }
        let label = active == nil ? "关闭 Agent，切回聊天" : "停止本轮并关闭 Agent"
        menu.addItem(withTitle: label, action: #selector(disableAgent), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: agent)
    }

    @objc private func disableAgent() {
        guard current.agentFolder != nil else { return }
        current.agentFolder = nil
        if active != nil { stop() } else { syncState() }
    }

    @objc private func chooseAgentFolder() {
        guard !closing, !webMode, config.vendor == .codex, !needsLogin, active == nil,
              directoryRequest == nil, modelTest == nil else { return }
        let chat = current
        let selected: URL?
        #if SFTP_TEST
            selected = testChooseWorkspace?()
        #else
            let picker = NSOpenPanel()
            picker.title = "为当前 Codex 对话开启 Agent"
            picker.prompt = "开启 Agent"
            picker.message = "请选择可信的本机工作目录。Codex 可执行命令、访问网络、读取本机文件并写入工作区。常规操作直接执行，额外权限会弹窗询问。授权仅在本次运行的当前对话中有效。"
            picker.directoryURL = chat.agentFolder?.url ?? projectFolder?()
            picker.canChooseFiles = false
            picker.canChooseDirectories = true
            picker.canCreateDirectories = true
            picker.allowsMultipleSelection = false
            selected = picker.runModal() == .OK ? picker.url : nil
        #endif
        guard let selected, !closing, current === chat, !needsLogin, !webMode, config.vendor == .codex,
              active == nil, directoryRequest == nil, modelTest == nil else { return }
        do {
            let folder = try KitAgentFolder(selected)
            #if !SFTP_TEST
                if folder.url.path != selected.standardizedFileURL.path ||
                    folder.url.path == FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path {
                    let check = NSAlert()
                    check.messageText = "确认授权实际目录"
                    check.informativeText = "Codex 可以在此目录执行命令、写入文件并联网。\n" + agentPlainText(folder.url.path)
                    check.addButton(withTitle: "取消")
                    check.addButton(withTitle: "授权此目录")
                    styleDialog(check)
                    guard check.runModal() == .alertSecondButtonReturn, chat === current,
                          !closing, !needsLogin, active == nil, folder.current else { return }
                }
            #endif
            // A directory snapshot was approved for a single read-only request.
            // Changing the execution context should not silently carry it forward.
            if current.directoryModel != nil { discardDirectory() }
            chat.agentFolder = folder
            syncState()
            focusPrompt()
        } catch { notify("Agent 工作目录不可用", error.localizedDescription) }
    }

    // Keep right-to-left overrides and terminal controls visible in the approval dialog.
    private func agentPlainText(_ source: String) -> String {
        var result = ""
        for u in source.unicodeScalars {
            switch u.value {
            case 9, 10: result.unicodeScalars.append(u)
            case 0...31, 127...159, 0x061C, 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF:
                result += String(format: "\\u{%04X}", u.value)
            default: result.unicodeScalars.append(u)
            }
        }
        return result
    }
    private func reviewApproval(_ request: CodexApproval, server owner: CodexServer,
                                reply: @escaping (Bool) -> Void) {
        reviewAgentPermission(chat: request.conversation, path: request.workspace,
                              title: request.title, detail: request.detail, owner: owner, reply: reply)
    }

    private func reviewAgentPermission(chat: CodexConversation, path: URL, title: String, detail: String,
                                       owner: CodexServer?, reply: (Bool) -> Void) {
        let row = current, turn = current.requestID
        func stillValid() -> Bool {
            guard !closing, owner === server, current === row, current.requestID == turn,
                  row.conversation === chat, current.job != nil, current.config.vendor == .codex,
                  !needsLogin, !webMode, !isHiddenOrHasHiddenAncestor,
                  let folder = row.agentFolder, folder.url.path == path.path, folder.current else { return false }
            #if SFTP_TEST
                return testApprovalDecision != nil
            #else
                return owner != nil && window?.isVisible == true && window?.isMiniaturized == false
            #endif
        }
        guard !approvalOpen, stillValid() else { reply(false); return }
        approvalOpen = true
        defer { approvalOpen = false }
        let allowed: Bool
        #if SFTP_TEST
            allowed = testApprovalDecision?(title, detail) ?? false
        #else
            let box = NSAlert()
            box.alertStyle = .warning
            box.messageText = "Codex Agent · " + title
            box.informativeText = "当前对话　" + agentPlainText(row.title) + "\n本机工作目录　" + agentPlainText(path.path)
                + "\n请核对下方操作。允许后可能访问工作区外的文件或执行额外的系统操作。"
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 205))
            scroll.hasVerticalScroller = true
            scroll.borderType = .lineBorder
            let text = NSTextView(frame: scroll.bounds)
            text.isRichText = false
            text.isEditable = false
            text.isSelectable = true
            text.isVerticallyResizable = true
            text.textContainer?.widthTracksTextView = true
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.string = agentPlainText(detail)
            scroll.documentView = text
            box.accessoryView = scroll
            box.addButton(withTitle: "拒绝").keyEquivalent = "\r"
            box.addButton(withTitle: "仅允许这一次").keyEquivalent = ""
            styleDialog(box)
            allowed = box.runModal() == .alertSecondButtonReturn
        #endif
        reply(allowed && stillValid())
    }

    #if SFTP_TEST
        var agentPathForTest: URL? { current.agentFolder?.url }
        func stopAgentForTest() { disableAgent() }
        func requestForTest(_ job: KitAIJob, at url: URL, sameChat: Bool = true) -> Bool {
            let origin = current
            origin.job = job
            var verdict: Bool?
            reviewAgentPermission(chat: sameChat ? origin.conversation : CodexConversation(), path: url,
                                  title: "执行命令", detail: "pwd", owner: server) {
                precondition(verdict == nil)
                verdict = $0
            }
            if origin.job === job { origin.job = nil }
            return verdict!
        }
    #endif
}
