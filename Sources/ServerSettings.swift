import AppKit

private final class SiteCaption: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SiteDialog: NSWindow, NSWindowDelegate {
    var mayCancel: (() -> Bool)?
    init(_ panel: NSView, title: String, initial: NSView, cancel: @escaping () -> Bool) {
        super.init(contentRect: panel.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.title = title
        DeskTheme.track(self)
        backgroundColor = Ink.frame
        isReleasedWhenClosed = false
        contentView = panel
        initialFirstResponder = initial
        mayCancel = cancel
        delegate = self
        center()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelOperation(nil)
        return false
    }
    override func cancelOperation(_ sender: Any?) {
        if mayCancel?() != false { NSApp.stopModal(withCode: .cancel) }
    }
    func run() {
        _ = NSApp.runModal(for: self)
        orderOut(nil)
        delegate = nil
        contentView = nil
    }
}

private func siteText(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func checkPassword(_ value: String, for target: SSHProfile) throws {
    if value.isEmpty { return }
    guard !SSHPasswords.account(for: target).isEmpty else { throw KError("保存密码前，请明确填写登录用户名。") }
    guard value.utf8.count <= 1022 && !value.utf8.contains(0) && !value.contains("\n") && !value.contains("\r")
    else {
        throw KError("密码过长或包含换行，无法保存。")
    }
}

private func siteScroll(_ host: Deck) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = host
    return scroll
}

// Secret text is short-lived. It never enters an SSHProfile or persisted JSON.
final class ServerFields: Deck {
    let nameBox = NSTextField(), host = NSTextField(), user = NSTextField(), port = NSTextField()
    let identity = NSTextField(), folder = NSTextField()
    let password = NSSecureTextField()
    let forget = NSButton(checkboxWithTitle: "移除已存密码", target: nil, action: nil)
    let choose = Tool("folder", "", "选择本机 SSH 私钥", Ink.sky)
    let passwordTitle = label("登录密码", 12, Ink.dim)
    private let identityTitle = label("SSH 私钥文件", 12, Ink.dim)
    let commandPreview = label("", 13, Ink.sky)
    private let sharedHint = label("沿用登录服务器的钥匙串密码", 13, Ink.dim)
    private let node: Bool
    private var initialValues = [String]()
    private var stored = false
    private var sameTarget = true

    init(node: Bool) {
        self.node = node
        super.init(.clear)
        place(0, 0, 612, 180)
        func slot(_ v: NSTextField, _ title: String, _ prompt: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
            let caption =
                v === password ? passwordTitle : v === identity ? identityTitle : label(title, 12, Ink.dim)
            add(caption, v)
            caption.place(x, y, w, 18)
            v.placeholderString = prompt
            v.bezelStyle = .roundedBezel
            v.font = face(13)
            v.textColor = Ink.text
            v.lineBreakMode = .byTruncatingMiddle
            v.cell?.isScrollable = true
            v.focusRingType = .default
            v.setAccessibilityLabel(title)
            v.place(x, y + 20, w, 26)
        }
        slot(nameBox, node ? "节点名称" : "服务器名称", node ? "例如 node01" : "例如 开发服务器", 0, 0, 204)
        slot(host, "IP 地址或主机名", node ? "节点 IP 或内网主机名" : "域名、IP 或 SSH 别名", 216, 0, 288)
        slot(port, "SSH 端口", "默认 22", 516, 0, 96)
        slot(user, "用户名", node ? "留空沿用服务器用户名" : "留空使用 SSH 配置", 0, 58, 204)
        slot(password, "登录密码", "留空使用密钥或连接时输入", 216, 58, 396)
        add(forget, sharedHint)
        sharedHint.place(216, 80, 396, 22)
        sharedHint.isHidden = true
        forget.font = face(12)
        forget.place(504, 57, 108, 19)
        forget.target = self
        forget.action = #selector(togglePassword)
        slot(folder, "远程起始目录", node ? "留空沿用服务器目录" : "留空进入登录目录", 0, 116, 204)
        slot(identity, "SSH 私钥文件", node ? "留空沿用服务器私钥" : "可选，例如 ~/.ssh/id_ed25519", 216, 116, 360)
        add(choose, commandPreview)
        commandPreview.place(216, 138, 396, 22)
        commandPreview.isHidden = true
        commandPreview.lineBreakMode = .byTruncatingMiddle
        choose.place(584, 136, 28, 26)
        choose.actionBlock = { [weak self] in
            let picker = NSOpenPanel()
            picker.showsHiddenFiles = true
            picker.canChooseDirectories = false
            picker.title = "选择 SSH 私钥文件"
            if picker.runModal() == .OK, let path = picker.url?.path { self?.identity.stringValue = path }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var values: [String] { [nameBox, host, user, port, identity, folder].map { siteText($0.stringValue) } }
    var changed: Bool { values != initialValues || !password.stringValue.isEmpty || forget.state == .on }
    private var shared = false
    private var viaGateway = false
    func configureNode(viaGateway: Bool, shared: Bool) {
        self.viaGateway = viaGateway
        self.shared = shared
        host.placeholderString = viaGateway ? "网关可识别的主机名，例如 node01" : "节点 IP 或内网主机名"
        port.placeholderString = viaGateway ? "网关配置" : "默认 22"
        user.placeholderString = viaGateway ? "留空使用网关的 SSH 配置" : "留空沿用服务器用户名"
        folder.placeholderString = viaGateway ? "留空进入节点登录目录" : "留空沿用服务器目录"
        passwordTitle.stringValue = viaGateway ? "节点密码" : "登录密码"
        identityTitle.stringValue = viaGateway ? "网关上的终端命令" : "SSH 私钥文件"
        identity.isHidden = viaGateway
        choose.isHidden = viaGateway
        commandPreview.isHidden = !viaGateway
        togglePassword()
    }
    func updatePasswordTarget(matches: Bool) {
        guard sameTarget != matches else { return }
        sameTarget = matches
        forget.state = .off
        password.stringValue = ""
        togglePassword()
    }
    @objc private func togglePassword() {
        forget.isHidden = !stored || !sameTarget || shared
        password.isEnabled = !shared && forget.state != .on
        password.isHidden = shared
        sharedHint.isHidden = !shared
        if stored && sameTarget && forget.state != .on {
            password.placeholderString = "已保存在钥匙串，留空保留原密码"
        } else {
            password.placeholderString =
                forget.state == .on ? "保存后移除旧密码" : (viaGateway ? "保存后自动填写，留空按提示验证" : "留空使用密钥或连接时输入")
        }
    }

    func load(_ p: SSHProfile, hasPassword: Bool) {
        nameBox.stringValue = p.name
        host.stringValue = p.host
        user.stringValue = p.user
        port.stringValue = p.port == 0 ? "" : String(p.port)
        identity.stringValue = p.identity
        folder.stringValue = p.folder
        initialValues = values
        stored = hasPassword
        sameTarget = true
        password.stringValue = ""
        forget.state = .off
        shared = false
        togglePassword()
    }

    var draft: SSHProfile {
        let v = values
        return SSHProfile(
            name: v[0].isEmpty ? v[1] : v[0], host: v[1], user: v[2], port: Int(v[3]) ?? 0,
            identity: viaGateway ? "" : v[4], folder: v[5])
    }
    func profile() throws -> SSHProfile {
        let p = draft
        guard !p.host.isEmpty else { throw KError(node ? "请填写计算节点的 IP 或主机名。" : "请填写服务器的 IP 或主机名。") }
        guard siteText(port.stringValue).isEmpty || (1...65535).contains(p.port) else {
            throw KError("SSH 端口请填写 1 至 65535，或留空。")
        }
        try p.validateSSH()
        return p
    }
}

final class ServerNodePanel: Deck, NSTextFieldDelegate {
    let fields = ServerFields(node: true)
    let route = NSPopUpButton(frame: .zero, pullsDown: false)
    let share = NSButton(checkboxWithTitle: "共用服务器密码", target: nil, action: nil)
    let routeHint = label("", 12, Ink.dim)
    let warning = label("", 12, Ink.gold)
    let confirm = Tool("", "添加节点", "", .white)
    let cancel = Tool("", "取消", "", Ink.text)
    private let parent: SSHProfile
    private let previous: SSHNode?
    private var result: (SSHNode, String, Bool)?

    init(parent: SSHProfile, node: SSHNode?, secret: String, remove: Bool, allowKeychain: Bool) {
        self.parent = parent
        previous = node
        super.init(Ink.frame)
        place(0, 0, 660, 320)
        let n = node ?? SSHNode(name: "", host: "")
        let head = label(parent.name + "  /  " + (node == nil ? "新节点" : n.name), 13, Ink.text, .medium)
        head.lineBreakMode = .byTruncatingMiddle
        head.toolTip = head.stringValue
        let rule = Deck(Ink.edge)
        add(head, route, share, fields, routeHint, warning, rule, confirm, cancel)
        head.place(24, 16, 258, 24)
        route.addItems(withTitles: ["通过登录服务器跳转", "直接连接节点", "登录网关后执行 SSH"])
        let useGateway = node?.viaGateway ?? parent.isLoginOnly
        route.selectItem(at: useGateway ? 2 : n.viaHost ? 0 : 1)
        route.font = face(13)
        route.menu?.font = face(13)
        route.target = self
        route.action = #selector(refresh)
        share.font = face(13)
        share.place(506, 17, 134, 22)
        share.state = n.sharePassword ? .on : .off
        share.target = self
        share.action = #selector(refresh)
        fields.place(24, 54, 612, 166)
        let draft = SSHProfile(
            name: n.name, host: n.host, user: n.user, port: n.port, identity: n.identity, folder: n.folder)
        fields.load(
            draft,
            hasPassword: allowKeychain && node != nil && !n.sharePassword && SSHPasswords.has(parent.forNode(n)))
        for field in [fields.host, fields.user, fields.port] { field.delegate = self }
        fields.password.stringValue = secret
        fields.forget.state = remove ? .on : .off
        routeHint.place(24, 224, 612, 21)
        rule.place(0, 260, W, 1)
        warning.place(24, 280, 402, 20)
        cancel.f = face(13)
        cancel.place(452, 275, 76, 30)
        cancel.actionBlock = { [weak self] in self?.window?.cancelOperation(nil) }
        confirm.text = node == nil ? "添加节点" : "更新节点"
        confirm.bg = C(kd: 0x3574D8)
        confirm.f = face(13, .medium)
        confirm.place(536, 275, 100, 30)
        confirm.keyEquivalent = "\r"
        confirm.actionBlock = { [weak self] in self?.accept() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var viaGateway: Bool { route.indexOfSelectedItem == 2 }
    func controlTextDidChange(_ obj: Notification) { updatePreview() }
    private func updatePreview() {
        if let previous {
            let current = fields.draft
            fields.updatePasswordTarget(
                matches: previous.viaGateway == viaGateway && previous.viaHost == (route.indexOfSelectedItem != 1)
                    && previous.host == current.host && previous.user == current.user
                    && previous.port == current.port)
        }
        guard viaGateway else { return }
        let host = siteText(fields.host.stringValue)
        let user = siteText(fields.user.stringValue)
        let port = siteText(fields.port.stringValue)
        let cmd =
            "ssh " + (port.isEmpty ? "" : "-p " + port + " ")
            + (user.isEmpty ? "" : user + "@") + (host.isEmpty ? "<节点主机名>" : host)
        fields.commandPreview.stringValue = cmd
        fields.commandPreview.toolTip = cmd
    }
    @objc private func refresh() {
        let shared = share.state == .on
        fields.configureNode(viaGateway: viaGateway, shared: shared)
        route.place(294, 14, 200, 29)
        updatePreview()
        if viaGateway {
            routeHint.stringValue =
                "经网关进入节点，终端、文件浏览和传输均在节点上操作。"
                + (shared ? "请仅与可信节点共用密码。" : "首次连接请核对主机指纹。")
        } else {
            let routeText = route.indexOfSelectedItem == 0 ? "通过 " + parent.host + " 跳转" : "从本机直连节点"
            routeHint.stringValue = routeText + (shared ? "。请仅向可信节点提供登录服务器的密码。" : "。密码可单独设置，留空使用 SSH 配置。")
        }
        routeHint.toolTip = routeHint.stringValue
        warning.stringValue = ""
    }
    func readNode() throws -> SSHNode {
        let p = try fields.profile()
        let node = SSHNode(
            name: p.name, host: p.host, user: p.user, port: p.port, identity: p.identity,
            folder: p.folder, viaHost: route.indexOfSelectedItem != 1,
            sharePassword: share.state == .on, id: previous?.id ?? UUID().uuidString,
            nestedSSH: viaGateway ? true : nil)
        let target = parent.forNode(node)
        try target.validateSSH()
        if node.sharePassword && SSHPasswords.account(for: parent).isEmpty {
            throw KError("共用密码前，请填写登录服务器的用户名。")
        }
        if !node.sharePassword && fields.forget.state != .on {
            try checkPassword(fields.password.stringValue, for: target)
        }
        return node
    }
    private func accept() {
        do {
            let n = try readNode()
            if parent.nodes.contains(where: { $0.id != n.id && $0.name == n.name }) { throw KError("此服务器已存在同名节点。") }
            let erase = !n.sharePassword && fields.forget.state == .on
            result = (n, !n.sharePassword && !erase ? fields.password.stringValue : "", erase)
            NSApp.stopModal(withCode: .OK)
        } catch {
            warning.stringValue = error.localizedDescription
            warning.toolTip = warning.stringValue
        }
    }
    func present() -> (SSHNode, String, Bool)? {
        let win = SiteDialog(self, title: previous == nil ? "添加计算节点" : "编辑计算节点", initial: fields.nameBox) { true }
        win.run()
        fields.password.stringValue = ""
        return result
    }
}

final class ServerSettingsPanel: Deck, NSTextFieldDelegate {
    let sidebar = Deck(Ink.surface)
    let serverRows = Deck(Ink.surface)
    let nodeRows = Deck(Ink.paper)
    private let nodeHeader = Deck(Ink.surface)
    private let nodeRowHeight: CGFloat = 36
    private let nodeColumns: [(title: String, x: CGFloat, width: CGFloat)] = [
        ("节点名称", 12, 121), ("主机", 144, 158), ("端口", 312, 53),
        ("连接方式", 376, 82), ("密码", 470, 54),
    ]
    private lazy var serverScroll = siteScroll(serverRows)
    private lazy var nodeScroll = siteScroll(nodeRows)
    let fields = ServerFields(node: false)
    let loginOnly = NSButton(checkboxWithTitle: "仅用于登录", target: nil, action: nil)
    let fileScope = label("", 12, Ink.dim)
    private let emptyNodeHint = label("", 12, Ink.dim)
    let addServer = Tool("plus", "", "新增服务器", Ink.sky)
    let removeServer = Tool("trash", "移除服务器", "移除当前服务器", Ink.dim)
    let addNode = Tool("plus", "添加节点", "", Ink.sky)
    let save = Tool("", "保存", "", Ink.text)
    let cancel = Tool("", "取消", "", Ink.text)
    let connect = Tool("", "保存并连接", "", .white)
    let serverTitle = label("", 13, Ink.text, .medium)
    let heading = label("", 13, Ink.text, .medium)
    let nodeTitle = label("", 13, Ink.text, .medium)
    let status = label("", 12, Ink.gold)
    private let allowKeychain: Bool
    private let terminalOnly: Bool
    private var loginOnlyOverride: Bool?
    private(set) var profiles: [SSHProfile]
    private(set) var editing: Int?
    private(set) var nodes = [SSHNode]()
    // Bind drafts to the exact destination chosen in the node dialog. The
    // login server can still change before the whole form is saved.
    private struct PasswordEdit {
        let account: String
        let value: String?  // nil requests removal
    }
    private var nodeSecrets = [String: PasswordEdit]()
    private var removed = [SSHProfile]()
    private var result: (profile: SSHProfile, connect: Bool)?
    var onProfilesChanged: (([SSHProfile]) -> Void)?
    private var prior: SSHProfile? { editing.map { profiles[$0] } }

    init(profiles: [SSHProfile], editing: Int? = nil, allowKeychain: Bool = true, terminalOnly: Bool = false) {
        self.profiles = profiles
        self.allowKeychain = allowKeychain
        self.terminalOnly = terminalOnly
        super.init(Ink.frame)
        place(0, 0, 892, 552)
        let sep = Deck(Ink.border)
        let foot = Deck(Ink.edge)
        let hint = label("密码保存在 macOS 钥匙串，连接时自动填写标准 SSH 密码。指纹、验证码等需手动确认。", 12, Ink.dim)
        let leftSideRule = Deck(Ink.edge)
        add(
            sidebar, sep, fields, heading, loginOnly, fileScope, hint, nodeTitle, addNode, nodeHeader, nodeScroll,
            status, foot,
            cancel, save, connect)
        sidebar.place(0, 0, 232, H)
        sidebar.add(serverTitle, addServer, serverScroll, leftSideRule, removeServer)
        sep.place(232, 0, 1, H)
        serverTitle.place(18, 16, 160, 22)
        addServer.place(190, 13, 28, 28)
        addServer.iconSize = 16
        serverScroll.place(8, 49, 216, 437)
        leftSideRule.place(0, 492, 232, 1)
        removeServer.place(10, 507, 153, 30)
        removeServer.f = face(13)
        removeServer.alignLeft = true
        removeServer.iconSize = 14
        heading.place(256, 16, 150, 22)
        fileScope.alignment = .right
        fileScope.place(406, 17, 338, 20)
        loginOnly.font = face(13)
        loginOnly.place(764, 16, 104, 22)
        loginOnly.toolTip = "勾选后，此服务器只作为登录入口。浏览和传输文件时选择下方的计算节点。"
        loginOnly.target = self
        loginOnly.action = #selector(changeLoginOnly)
        for field in [fields.host, fields.user, fields.port] { field.delegate = self }
        fields.place(256, 49, 612, 166)
        hint.place(256, 219, 612, 20)
        hint.toolTip = hint.stringValue
        nodeTitle.place(256, 254, 376, 24)
        addNode.place(770, 252, 98, 28)
        addNode.f = face(13, .medium)
        addNode.iconSize = 15
        addNode.textColor = Ink.sky
        nodeHeader.place(256, 288, 612, 28)
        for column in nodeColumns {
            let l = label(column.title, 12, Ink.dim)
            nodeHeader.add(l)
            l.place(column.x, 4, column.width, 20)
        }
        nodeScroll.place(256, 316, 612, 144)
        status.place(256, 465, 612, 21)
        foot.place(233, 492, 659, 1)
        let footer = label("设置将在下次连接时生效", 12, Ink.dim)
        add(footer)
        footer.place(256, 512, 240, 20)
        cancel.f = face(13)
        save.f = face(13, .medium)
        connect.f = face(13, .medium)
        save.bg = Ink.hover
        connect.bg = C(kd: 0x3574D8)
        let primaryWidth: CGFloat = terminalOnly ? 144 : 124
        cancel.place(868 - primaryWidth - 176, 507, 76, 30)
        save.place(868 - primaryWidth - 90, 507, 80, 30)
        connect.place(868 - primaryWidth, 507, primaryWidth, 30)
        save.keyEquivalent = "\r"
        addServer.actionBlock = { [weak self] in self?.select(nil) }
        removeServer.actionBlock = { [weak self] in self?.deleteServer() }
        addNode.actionBlock = { [weak self] in self?.editNode(nil) }
        save.actionBlock = { [weak self] in self?.finish(false) }
        connect.actionBlock = { [weak self] in self?.finish(true) }
        cancel.actionBlock = { [weak self] in self?.window?.cancelOperation(nil) }
        load(editing)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func site(_ values: SSHProfile) -> SSHProfile {
        var p = values
        p.nodes = nodes
        p.loginOnly = loginOnlyOverride
        return p
    }

    func controlTextDidChange(_ obj: Notification) {
        refreshScope()
    }

    @objc private func changeLoginOnly() {
        loginOnlyOverride = loginOnly.state == .on
        refreshScope()
    }

    private func refreshScope() {
        let p = site(fields.draft)
        if let prior {
            fields.updatePasswordTarget(
                matches: p.host == prior.host && p.user == prior.user && p.port == prior.port)
        }
        let gateway = p.isLoginOnly
        loginOnly.state = gateway ? .on : .off
        fileScope.stringValue = gateway ? "文件浏览和传输仅使用计算节点" : "可在此服务器或计算节点上管理文件"
        emptyNodeHint.stringValue = gateway ? "添加计算节点后即可浏览和传输文件" : "仅连接这台服务器时，可跳过此项"
        connect.text = terminalOnly ? "保存并新建终端" : (gateway ? "保存并选节点" : "保存并连接")
        connect.setAccessibilityLabel(connect.text)
        connect.isEnabled = terminalOnly || !gateway || !p.sftpNodes.isEmpty
        connect.toolTip = connect.isEnabled ? nil : "请先添加可以浏览文件的节点，也可以先保存服务器"
    }

    private func load(_ index: Int?) {
        editing = index.flatMap { profiles.indices.contains($0) ? $0 : nil }
        let p = prior ?? SSHProfile(name: "", host: "", user: "", port: 0, identity: "", folder: "~")
        fields.load(p, hasPassword: allowKeychain && prior != nil && SSHPasswords.has(p))
        loginOnlyOverride = p.loginOnly
        nodes = p.nodes
        nodeSecrets.removeAll()
        removed.removeAll()
        heading.stringValue = editing == nil ? "新增服务器" : "编辑服务器"
        serverTitle.stringValue = "服务器 (\(profiles.count))"
        removeServer.isEnabled = editing != nil
        status.stringValue = ""
        serverRows.subviews.forEach { $0.removeFromSuperview() }
        serverRows.place(0, 0, 216, CGFloat(profiles.count + (editing == nil ? 1 : 0)) * 56)
        var list = profiles
        if editing == nil {
            list.append(SSHProfile(name: "新服务器", host: "填写连接信息", user: "", port: 0, identity: "", folder: ""))
        }
        for (i, item) in list.enumerated() {
            let isNew = i >= profiles.count
            let selected = editing == i || isNew
            let button = Tool(isNew ? "plus.circle" : "server.rack", "", "", selected ? Ink.sky : Ink.dim)
            button.active = selected
            button.alignLeft = true
            button.iconSize = 17
            button.pad = 10
            button.place(0, CGFloat(i * 56), 214, 52)
            button.toolTip = item.name + "  ·  " + item.host + (isNew ? "" : "  ·  \(item.nodes.count) 个节点")
            button.setAccessibilityLabel(button.toolTip)
            button.actionBlock = { [weak self] in if !isNew { self?.select(i) } }
            let title = SiteCaption(labelWithString: item.name)
            let detail = SiteCaption(labelWithString: item.host)
            let count = SiteCaption(labelWithString: isNew ? "" : "\(item.nodes.count) 节点")
            count.font = face(12)
            count.textColor = selected ? Ink.sky : Ink.dim
            count.alignment = .right
            title.font = face(13, selected ? .medium : .regular)
            title.textColor = Ink.text
            detail.font = face(12)
            detail.textColor = selected ? Ink.text : Ink.dim
            title.lineBreakMode = .byTruncatingMiddle
            detail.lineBreakMode = .byTruncatingMiddle
            button.add(title, detail, count)
            let reserved = isNew ? 0 : min(75, ceil(count.intrinsicContentSize.width) + 5)
            title.place(35, 6, 164 - reserved, 20)
            count.place(202 - reserved, 6, reserved, 20)
            detail.place(35, 26, 167, 19)
            serverRows.add(button)
            if selected { serverRows.scrollToVisible(button.frame) }
        }
        refreshNodes()
        nodeRows.scroll(.zero)
    }

    private func canDiscard() -> Bool {
        let dirty =
            fields.changed || nodes != (prior?.nodes ?? []) || !nodeSecrets.isEmpty
            || (loginOnly.state == .on) != (prior?.isLoginOnly ?? false)
        return !dirty || ask("放弃未保存的设置？", "当前更改还没有保存。", ["放弃更改", "继续编辑"], danger: true) == 0
    }

    private func select(_ index: Int?) {
        guard index != editing, canDiscard() else { return }
        load(index)
        window?.makeFirstResponder(fields.nameBox)
    }

    private func refreshNodes() {
        refreshScope()
        nodeTitle.stringValue = "计算节点 (\(nodes.count))"
        nodeRows.subviews.forEach { $0.removeFromSuperview() }
        nodeHeader.isHidden = nodes.isEmpty
        let tableHeight = CGFloat(nodes.count) * nodeRowHeight
        nodeScroll.place(256, nodes.isEmpty ? 288 : 316, 612, nodes.isEmpty ? 172 : min(144, tableHeight))
        nodeRows.place(0, 0, 612, nodes.isEmpty ? 172 : tableHeight)
        if nodes.isEmpty {
            let empty = label("尚未添加节点", 13, Ink.text)
            let note = emptyNodeHint
            let symbol = NSImageView()
            symbol.image = kdSymbol("cpu", 21)
            symbol.contentTintColor = Ink.dim
            empty.alignment = .center
            note.alignment = .center
            nodeRows.add(symbol, empty, note)
            symbol.place(291, 42, 30, 26)
            empty.place(16, 76, 580, 21)
            note.place(16, 100, 580, 20)
        }
        for (i, node) in nodes.enumerated() {
            let y = CGFloat(i) * nodeRowHeight
            let edit = Tool("pencil", "", "编辑 " + node.name, Ink.dim)
            let remove = Tool("trash", "", "删除 " + node.name, Ink.dim)
            edit.iconSize = 15
            remove.iconSize = 15
            edit.actionBlock = { [weak self] in self?.editNode(i) }
            remove.actionBlock = { [weak self] in self?.deleteNode(i) }
            let rule = Deck(Ink.frame)
            nodeRows.add(edit, remove, rule)
            edit.place(540, y + 5, 26, 26)
            remove.place(570, y + 5, 26, 26)
            rule.place(12, y + nodeRowHeight - 1, 588, 1)
            rule.isHidden = i == nodes.count - 1
            let cells: [(String, C)] = [
                (node.name, Ink.text), (node.host, Ink.text),
                (node.port == 0 ? "默认" : "\(node.port)", Ink.dim),
                (node.viaGateway ? "经网关" : node.viaHost ? "登录机跳转" : "直连", Ink.text),
                (node.sharePassword ? "共用" : "独立", Ink.dim),
            ]
            for (column, cell) in zip(nodeColumns, cells) {
                let (text, ink) = cell
                let l = label(text, 13, ink)
                l.lineBreakMode = .byTruncatingMiddle
                l.toolTip = text
                l.place(column.x, y + 7, column.width, 22)
                nodeRows.add(l)
            }
        }
    }

    private func notify(_ s: String) {
        status.stringValue = s
        status.toolTip = s
    }

    private func editNode(_ index: Int?) {
        do {
            let p = site(try fields.profile())
            let node = index.map { nodes[$0] }
            let pending = node.flatMap { n -> PasswordEdit? in
                guard let edit = nodeSecrets[n.id], edit.account == SSHPasswords.account(for: p.forNode(n))
                else { return nil }
                return edit
            }
            let helper = ServerNodePanel(
                parent: p, node: node, secret: pending?.value ?? "",
                remove: pending != nil && pending?.value == nil, allowKeychain: allowKeychain)
            guard let (next, secret, erase) = helper.present() else { return }
            stageNode(next, secret: secret, erase: erase)
            if index == nil {
                nodeRows.scrollToVisible(
                    NSRect(x: 0, y: nodeRows.H - nodeRowHeight, width: 20, height: nodeRowHeight))
            }
        } catch { notify(error.localizedDescription) }
    }

    func stageNode(_ next: SSHNode, secret: String = "", erase: Bool = false) {
        if let index = nodes.firstIndex(where: { $0.id == next.id }) {
            nodes[index] = next
        } else {
            nodes.append(next)
        }
        if !next.sharePassword && (erase || !secret.isEmpty) {
            let key = SSHPasswords.account(for: site(fields.draft).forNode(next))
            nodeSecrets[next.id] = PasswordEdit(account: key, value: erase ? nil : secret)
        } else {
            nodeSecrets.removeValue(forKey: next.id)
        }
        refreshNodes()
        notify("保存服务器设置后，节点变更将生效。")
    }

    private func owned(_ p: SSHProfile) -> [SSHProfile] {
        [p] + p.nodes.filter { !$0.sharePassword }.map { p.forNode($0) }
    }

    private func unused(_ candidates: [SSHProfile], keep: [SSHProfile]) -> [SSHProfile] {
        let kept = Set(keep.flatMap { owned($0) }.map { SSHPasswords.account(for: $0) })
        return candidates.filter { !kept.contains(SSHPasswords.account(for: $0)) }
    }

    private func confirmRemoval(_ title: String, _ details: String, candidates: [SSHProfile]) -> Bool? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = details
        let remove = alert.addButton(withTitle: "移除")
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        alert.addButton(withTitle: "返回").keyEquivalent = "\r"
        if allowKeychain && candidates.contains(where: { SSHPasswords.has($0) }) {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "同时清除不再使用的钥匙串密码"
            alert.suppressionButton?.state = .off
        }
        styleDialog(alert)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return alert.suppressionButton?.state == .on
    }

    private func deleteNode(_ index: Int) {
        let old = nodes[index]
        let candidates =
            prior.map { p in
                p.nodes.filter { $0.id == old.id && !$0.sharePassword }.map { p.forNode($0) }
            } ?? []
        guard
            let clear = confirmRemoval(
                "移除节点“" + old.name + "”？", "保存服务器设置后生效。正在运行的 SSH 会话不会中断。",
                candidates: candidates)
        else { return }
        if clear { removed.append(contentsOf: candidates) }
        nodes.remove(at: index)
        nodeSecrets.removeValue(forKey: old.id)
        refreshNodes()
        notify("保存服务器设置后，节点变更将生效。")
    }

    private func deleteServer() {
        guard let index = editing, let p = prior else { return }
        var others = profiles
        others.remove(at: index)
        let candidates = unused(owned(p), keep: others)
        let body = "立即移除本机保存的服务器和下属节点，以及此页未保存的修改。远程文件及已打开的 SSH 会话不受影响。"
        guard let clear = confirmRemoval("移除服务器“" + p.name + "”？", body, candidates: candidates) else { return }
        do {
            if allowKeychain && clear { for target in candidates { try SSHPasswords.delete(for: target) } }
            profiles = others
            onProfilesChanged?(others)
            load(others.isEmpty ? nil : min(index, others.count - 1))
            notify("已移除服务器 " + p.name)
        } catch { notify(error.localizedDescription) }
    }

    private func checkSharing(_ p: SSHProfile) throws {
        let authorize = p.nodes.filter { n in
            guard n.sharePassword else { return false }
            guard let before = prior, let old = before.nodes.first(where: { $0.id == n.id }),
                old.sharePassword, SSHPasswords.account(for: p) == SSHPasswords.account(for: before)
            else { return true }
            let a = before.forNode(old)
            let b = p.forNode(n)
            return a.host != b.host || a.port != b.port || a.user != b.user || a.jumpIdentity != b.jumpIdentity
                || a.viaGateway != b.viaGateway
        }
        guard !authorize.isEmpty else { return }
        let endpoints = authorize.map { n -> String in
            let target = p.forNode(n)
            return (target.user.isEmpty ? "" : target.user + "@") + target.host
                + (target.port == 0 ? "" : ":\(target.port)")
        }
        let list =
            endpoints.prefix(8).joined(separator: "\n")
            + (endpoints.count > 8 ? "\n… 共 \(endpoints.count) 个节点" : "")
        let text = "连接以下节点时，RepublicIDE 可使用登录服务器 \(p.host) 的钥匙串密码。请先核实每个目标都可信。\n\n" + list
        guard ask("允许节点共用服务器密码？", text, ["允许共用", "返回"], danger: true) == 0 else {
            throw KError("尚未保存。可在节点编辑窗口取消共用服务器密码。")
        }
    }

    @discardableResult func persist() throws -> SSHProfile {
        let p = site(try fields.profile())
        guard !profiles.enumerated().contains(where: { $0.offset != editing && $0.element.name == p.name }) else {
            throw KError("已有同名服务器，请更换名称。")
        }
        guard Set(nodes.map(\.name)).count == nodes.count else { throw KError("同一服务器的节点名称不能重复。") }
        var next = profiles
        if let editing { next[editing] = p } else { next.append(p) }
        var writes = [(SSHProfile, String)]()
        var erase = unused(removed, keep: next)
        let keep = next.flatMap { owned($0) }.map { SSHPasswords.account(for: $0) }
        func forgetPrevious(_ before: SSHProfile, now: SSHProfile) throws {
            let key = SSHPasswords.account(for: before)
            let mine = key == SSHPasswords.account(for: now) ? 1 : 0
            guard keep.filter({ $0 == key }).count <= mine else {
                throw KError("其他配置仍在使用同一登录密码，无法单独移除。")
            }
            erase.append(before)
        }
        if fields.forget.state == .on, let prior {
            try forgetPrevious(prior, now: p)
        } else if !fields.password.stringValue.isEmpty {
            writes.append((p, fields.password.stringValue))
        }
        for n in p.nodes {
            let target = p.forNode(n)
            try target.validateSSH()
            if n.sharePassword {
                if SSHPasswords.account(for: p).isEmpty { throw KError("请填写登录服务器用户名后再共用密码。") }
                continue
            }
            guard let edit = nodeSecrets[n.id] else { continue }
            guard edit.account == SSHPasswords.account(for: target) else {
                throw KError("登录信息已变更，请重新编辑节点“" + n.name + "”并确认密码。")
            }
            if let password = edit.value {
                writes.append((target, password))
            } else {
                try forgetPrevious(target, now: target)
            }
        }
        var keys = Set<String>()
        for (target, secret) in writes {
            try checkPassword(secret, for: target)
            guard keys.insert(SSHPasswords.account(for: target)).inserted else {
                throw KError("同一个登录地址、端口、用户和跳转路径只能设置一次密码。")
            }
        }
        if allowKeychain {
            try checkSharing(p)
            for (target, value) in writes { try SSHPasswords.save(value, for: target) }
            for target in erase { try SSHPasswords.delete(for: target) }
        }
        profiles = next
        fields.password.stringValue = ""
        nodeSecrets.removeAll()
        onProfilesChanged?(next)
        return p
    }
    private func finish(_ connect: Bool) {
        do {
            let p = try persist()
            result = (p, connect)
            NSApp.stopModal(withCode: .OK)
        } catch { notify(error.localizedDescription) }
    }
    func present() -> (profile: SSHProfile, connect: Bool)? {
        let win = SiteDialog(self, title: "服务器设置", initial: editing == nil ? fields.nameBox : fields.host) {
            [weak self] in
            self?.canDiscard() ?? true
        }
        win.run()
        fields.password.stringValue = ""
        nodeSecrets.removeAll()
        return result
    }
}
