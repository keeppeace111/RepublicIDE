import AppKit

/// Terminal input always goes to this session's private PTY. The editor and the AI conversation are independent.
final class ShellSession {
    let screen = TerminalView()
    let pty = SSHPTY()
    let site: SSHProfile
    let directory: String?
    let serial: Int
    var ended = false
    var hasOutput = false
    var stage: String?
    var manualNode = false
    #if SFTP_TEST
        fileprivate var fixtureDirectory: String?
        fileprivate var localFixture = false
    #endif
    let tab = Tool("terminal")
    let close = Tool("xmark", "", "关闭这个终端")
    var label: String { site.terminalLabel }
    init(_ profile: SSHProfile, path: String?, id: Int) {
        site = profile
        directory = path
        serial = id
        tab.text = profile.name + "  " + String(id)
        tab.alignLeft = true
        tab.pad = 7
        tab.iconSize = 14
        tab.toolTip = profile.name + "   ·   " + label + "   ·   " + (path ?? "登录目录")
        close.iconSize = 10
        screen.onInput = { [weak self] bytes in
            guard let s = self, !s.ended else { return }
            s.pty.send(bytes)
        }
        screen.onResize = { [weak self] cols, rows in self?.pty.resize(columns: cols, rows: rows) }
    }
    func stop() {
        screen.onInput = nil
        screen.onResize = nil
        pty.onOutput = nil
        pty.onExit = nil
        pty.onStage = nil
        pty.stop()
        ended = true
    }
}

final class TerminalPane: Deck {
    let header = Deck(Ink.frame), placeholder = Deck(Ink.paper)
    let title = label("终端", 13, Ink.text, .medium)
    let chooseTarget = Tool("plus", "服务器 / 节点", "选择服务器或节点，新建终端  ⇧⌘T", Ink.sky)
    let switcher = Tool("square.stack", "", "查看全部终端", Ink.dim)
    let divider = Deck(Ink.edge)
    let activeLine = Deck(Ink.blue), separator = Deck(Ink.edge)
    let more = Tool("ellipsis", "", "终端操作")
    let maximize = Tool("arrow.up.left.and.arrow.down.right", "", "最大化终端  ⇧⌘↩", Ink.dim)
    var onMaximize: (() -> Void)?
    let reconnect = Tool("arrow.clockwise", "", "在同一目录重新连接")
    let statusLabel = label("", 12, Ink.dim)
    let initial = label("远程命令行", 13, Ink.text, .medium)
    let explain = label("选择服务器或节点，打开独立的 SSH 会话", 12, Ink.dim)
    let launch = Tool("terminal", "新建终端", "新建远程终端", .white)
    var onNew: (() -> Void)?
    var onChooseTarget: (() -> Void)?
    var onSelectedSession: ((ShellSession?) -> Void)?
    var sessions = [ShellSession]()
    private var serial = 0
    var selected: ShellSession?
    var hasLive: Bool { sessions.contains { !$0.ended } }
    var defaultProfile: SSHProfile? { didSet { refresh() } }
    var defaultDirectory: String?
    var focused: Bool {
        guard let first = window?.firstResponder as? NSView, let s = selected else { return false }
        return first === s.screen || first.isDescendant(of: s.screen)
    }
    override init(_ bg: C = Ink.paper) {
        super.init(bg)
        add(header, placeholder, divider)
        placeholder.add(initial, explain, launch)
        initial.alignment = .center
        explain.alignment = .center
        launch.bg = C(kd: 0x3574D8)
        header.add(title, chooseTarget, separator, activeLine, switcher, statusLabel, more, reconnect, maximize)
        maximize.actionBlock = { [weak self] in self?.onMaximize?() }
        launch.f = WorkType.heading
        chooseTarget.tail = "chevron.down"
        chooseTarget.alignLeft = true
        chooseTarget.iconSize = 15
        chooseTarget.textColor = Ink.text
        chooseTarget.f = WorkType.detail
        switcher.tail = "chevron.down"
        switcher.iconSize = 13
        switcher.alignLeft = true
        chooseTarget.actionBlock = { [weak self] in
            if let choose = self?.onChooseTarget { choose() } else { self?.newSession() }
        }
        switcher.actionBlock = { [weak self] in self?.showSessions() }
        launch.actionBlock = { [weak self] in self?.newSession() }
        more.actionBlock = { [weak self] in
            guard let me = self, let item = me.selected else { return }
            let menu = workMenu()
            menu.option("复制选中内容     ⌘C", "doc.on.doc") { item.screen.copySelection() }
            if !item.ended {
                menu.option("粘贴到终端         ⌘V", "doc.on.clipboard") { item.screen.pasteFromClipboard() }
            }
            if item.site.viaGateway {
                menu.option("新开普通 SSH 终端（手动验证节点）", "terminal") {
                    me.open(item.site, directory: nil, manualNode: true)
                }.toolTip = "先登录网关，再直接运行 ssh 进入节点默认目录。由你确认节点登录提示。"
            }
            menu.option("同步终端尺寸", "arrow.triangle.2.circlepath") {
                item.screen.fitGrid()
                item.pty.resize(columns: item.screen.columns, rows: item.screen.rows)
            }
            menu.option("清屏                    ⌘K", "clear") { me.clearScreen() }
            menu.addItem(.separator())
            menu.option("关闭当前终端", "xmark") { me.close(item) }
            menu.pop(me.more)
        }
        reconnect.actionBlock = { [weak self] in
            guard let me = self, let s = me.selected,
                me.close(s, withoutPrompt: false, notify: false)
            else { return }
            #if SFTP_TEST
                if let directory = s.fixtureDirectory {
                    try? me.openFixture(in: directory, site: s.localFixture ? nil : s.site)
                    return
                }
            #endif
            me.open(s.site, directory: s.directory, manualNode: s.manualNode)
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    func clearScreen() {
        selected?.screen.clear()
        selected?.screen.focus()
    }
    func newSession() {
        if let onNew {
            onNew()
        } else if let p = defaultProfile {
            open(p, directory: defaultDirectory)
        } else if let s = selected {
            open(s.site, directory: s.directory)
        } else {
            onChooseTarget?()
        }
    }
    func reveal() {
        if let selected { selected.screen.focus() } else { newSession() }
    }
    private func showSessions() {
        let menu = workMenu()
        for item in sessions {
            let caption = "\(item.serial)   \(item.site.name)    ·    \(item.label)" + (item.ended ? "   已结束" : "")
            let option = menu.option(caption, item.ended ? "stop.circle" : "terminal") { [weak self, weak item] in
                if let item { self?.switchTo(item) }
            }
            option.state = selected === item ? .on : .off
            option.toolTip = item.directory
        }
        if !sessions.isEmpty { menu.addItem(.separator()) }
        menu.option("新建终端…", "plus") { [weak self] in self?.newSession() }
        menu.pop(switcher)
    }
    func refresh() {
        let s = selected
        placeholder.isHidden = s != nil
        switcher.isHidden = sessions.count < 2
        switcher.text = String(sessions.count)
        explain.stringValue =
            defaultProfile.map { "可在 " + $0.name + " 当前目录打开终端，或另选服务器与节点" }
            ?? "从服务器或计算节点新建独立的 SSH 会话"
        if let current = s {
            statusLabel.stringValue =
                (current.ended
                    ? "会话结束   " : (current.stage.map { $0 + "   " } ?? (current.hasOutput ? "" : "正在连接   ")))
                + current.label
            statusLabel.toolTip = current.tab.toolTip
            let activeColor = current.site.viaGateway ? Ink.sky : Ink.green
            statusLabel.textColor = current.ended ? Ink.dim : (current.hasOutput ? activeColor : Ink.gold)
        }
        more.isHidden = s == nil
        activeLine.isHidden = s == nil
        separator.isHidden = s == nil
        reconnect.isHidden = s?.ended != true
        for item in sessions {
            item.tab.bg = nil
            item.tab.color = item.ended ? Ink.faint : (item === s ? Ink.sky : Ink.dim)
            item.tab.textColor = item.ended || item !== s ? Ink.dim : Ink.text
            item.screen.isHidden = item !== s
        }
        needsLayout = true
    }
    func switchTo(_ s: ShellSession) {
        guard sessions.contains(where: { $0 === s }) else { return }
        let changed = selected !== s
        focus(s)
        if changed { notifySelection() }
    }
    private func notifySelection() {
        #if SFTP_TEST
            if selected?.localFixture == true { return }
        #endif
        if let s = selected, !s.ended, s.pty.isRunning {
            onSelectedSession?(s)
        } else {
            onSelectedSession?(nil)
        }
    }
    private func focus(_ s: ShellSession) {
        selected = s
        refresh()
        layoutSubtreeIfNeeded()
        s.screen.focus()
    }
    private func prepare(_ site: SSHProfile, _ directory: String?) -> ShellSession? {
        if sessions.count >= 10 {
            _ = ask("已打开 10 个终端", "请从会话列表中选择并关闭不再使用的终端。")
            return nil
        }
        serial += 1
        let s = ShellSession(site, path: directory, id: serial)
        sessions.append(s)
        header.add(s.tab, s.close)
        add(s.screen)
        s.tab.actionBlock = { [weak self, weak s] in if let s = s { self?.switchTo(s) } }
        s.close.actionBlock = { [weak self, weak s] in if let s = s { self?.close(s) } }
        s.pty.onStage = { [weak self, weak s] label in
            guard let s, !s.ended else { return }
            s.stage = label
            self?.refresh()
        }
        s.pty.onOutput = { [weak self, weak s] data in
            guard let s = s, !s.ended else { return }
            if s.stage == "节点通道已建立" {
                s.stage = nil
                self?.refresh()
            }
            if !s.hasOutput {
                s.hasOutput = true
                self?.refresh()
            }
            s.screen.feed(data)
        }
        s.pty.onExit = { [weak self, weak s] code in
            guard let s = s, !s.ended else { return }
            s.ended = true
            let text = code == 0 ? "会话已结束" : "连接已关闭，退出码 " + String(code)
            s.screen.feed(Data(("\r\n\u{1B}[0;90m[" + text + "]\u{1B}[0m\r\n").utf8))
            if code == 255 && s.site.viaGateway && !s.manualNode {
                let note = "可从终端右上角的“…”新开普通 SSH 终端，单独验证节点。"
                s.screen.feed(Data((note + "\r\n").utf8))
            }
            self?.refresh()
            if self?.selected === s { self?.notifySelection() }
        }
        // Layout first to size the PTY. Report the target only after launch.
        focus(s)
        return s
    }
    func open(_ profile: SSHProfile, directory: String?, manualNode: Bool = false) {
        guard let s = prepare(profile, directory) else { return }
        s.manualNode = manualNode
        do {
            try s.pty.start(
                profile: profile, directory: directory, columns: s.screen.columns,
                rows: s.screen.rows, manualNode: manualNode)
            if profile.viaGateway {
                let hint = profile.terminalLabel + (manualNode ? "  ·  普通 SSH，手动验证节点" : "  ·  正在连接计算节点")
                s.screen.feed(Data(("\u{1B}[0;90m" + hint + "\u{1B}[0m\r\n").utf8))
            }
        } catch {
            s.ended = true
            s.screen.feed(Data(("SSH 启动失败  " + error.localizedDescription + "\r\n").utf8))
            refresh()
        }
        if selected === s { notifySelection() }
    }
    #if SFTP_TEST
        func openFixture(in directory: String = ".", site: SSHProfile? = nil) throws {
            let profile =
                site
                ?? SSHProfile(
                    name: "本机 PTY 测试", host: "localhost", user: "", port: 0, identity: "", folder: "~")
            guard let s = prepare(profile, nil) else { throw KError("测试终端创建失败") }
            s.fixtureDirectory = directory
            s.localFixture = site == nil
            defer { if selected === s { notifySelection() } }
            do {
                try s.pty.startTest(
                    shell: "/bin/sh",
                    arguments: [
                        "-c", "cd \"$1\" && export PS1='test $ '; unset ENV; exec /bin/sh -i", "sh", directory,
                    ], columns: s.screen.columns, rows: s.screen.rows)
            } catch {
                s.ended = true
                refresh()
                throw error
            }
        }
    #endif
    @discardableResult func close(_ s: ShellSession, withoutPrompt: Bool = false) -> Bool {
        close(s, withoutPrompt: withoutPrompt, notify: true)
    }
    @discardableResult private func close(_ s: ShellSession, withoutPrompt: Bool, notify: Bool) -> Bool {
        if !withoutPrompt && !s.ended
            && ask("关闭此 SSH 会话？", s.label + "\n此终端中运行的前台命令可能中断。", ["关闭终端", "返回"], danger: true) != 0
        {
            return false
        }
        s.stop()
        s.screen.removeFromSuperview()
        s.tab.removeFromSuperview()
        s.close.removeFromSuperview()
        sessions.removeAll { $0 === s }
        let changed = selected === s
        if changed { selected = sessions.last }
        refresh()
        selected?.screen.focus()
        #if SFTP_TEST
            if selected == nil && s.localFixture { return true }
        #endif
        if notify && changed { notifySelection() }
        return true
    }
    func stopAll() { for s in sessions { close(s, withoutPrompt: true, notify: false) } }
    override func layout() {
        super.layout()
        let hh: CGFloat = 37
        header.place(0, 0, W, hh)
        divider.place(0, hh, W, 1)
        placeholder.place(0, hh + 1, W, H - hh - 1)
        let cy = placeholder.H / 2
        initial.isHidden = placeholder.H < 132
        if placeholder.H < 88 {
            explain.place(W / 2 - 239, cy - 10, 325, 20)
            launch.place(W / 2 + 102, cy - 14, 113, 28)
        } else {
            initial.place(12, cy - 50, W - 24, 22)
            explain.place(12, cy - (initial.isHidden ? 28 : 22), W - 24, 21)
            launch.place(W / 2 - 57, cy + (initial.isHidden ? 1 : 10), 114, 28)
        }
        title.place(14, 9, 34, 21)
        chooseTarget.place(50, 5, 144, 27)
        separator.place(205, 10, 1, 17)
        var controls = W - (reconnect.isHidden ? 75 : 105)
        if !switcher.isHidden {
            controls -= 78
            switcher.place(controls, 6, 75, 25)
        }
        let available = max(55, controls - 224)
        let count = min(sessions.count, max(1, Int(available / 119)))
        let index = sessions.firstIndex(where: { $0 === selected }) ?? 0
        let start = max(0, min(sessions.count - count, index - count + 1))
        let tabWidth = min(168, floor(available / CGFloat(max(1, count))))
        var x: CGFloat = 218
        for (i, s) in sessions.enumerated() {
            let visible = (start..<(start + count)).contains(i)
            s.tab.isHidden = !visible
            s.close.isHidden = !visible
            if visible {
                s.tab.place(x, 5, tabWidth - 25, 27)
                s.close.place(x + tabWidth - 25, 8, 20, 21)
                if s === selected { activeLine.place(x, hh - 2, tabWidth - 4, 2) }
                x += tabWidth
            }
            s.screen.place(0, hh + 1, W, H - hh - 1)
            s.screen.fitGrid()
        }
        statusLabel.alignment = .right
        statusLabel.isHidden = selected == nil || controls - x < 104
        statusLabel.place(x + 6, 10, controls - x - 15, 19)
        maximize.place(W - 67, 6, 26, 25)
        reconnect.place(W - 97, 6, 26, 25)
        more.place(W - 37, 6, 26, 25)
    }
}
