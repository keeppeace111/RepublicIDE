import AppKit

// A single, fresh SFTP listing is sufficient. Encode only an allow-list of
// fields and truncate between entries so even a full attachment is valid JSON.
func remoteDirectorySnapshot(_ nodes: [Node], matching filter: String = "") throws -> String {
    let match = filter.trimmingCharacters(in: .whitespaces)
    struct Entry: Encodable {
        let name: String
        let type: String
        let sizeBytes: Int64?
        let modifiedUTC: Date?
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = .sortedKeys
    var body = Data(#"{"entries":["#.utf8)
    let end = Data(#"],"truncated":false}"#.utf8)
    var first = true
    for node in nodes {
        let name = node.name
        guard name.utf8.first != 46, validName(name), match.isEmpty || name.localizedCaseInsensitiveContains(match) else { continue }
        let entry = Entry(
            name: name, type: node.link ? "symlink" : node.dir ? "directory" : "file",
            sizeBytes: node.link || node.dir || node.size < 0 ? nil : node.size, modifiedUTC: node.modified)
        let row = try encoder.encode(entry)
        guard body.count + (first ? 0 : 1) + row.count + end.count <= 32 * 1024 else {
            body.append(contentsOf: #"],"truncated":true}"#.utf8)
            return String(decoding: body, as: UTF8.self)
        }
        if !first { body.append(44) }
        body.append(row)
        first = false
    }
    body.append(end)
    return String(decoding: body, as: UTF8.self)
}

private final class TopBar: Deck {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: e) }
    }
}
final class Desk: NSObject, NSWindowDelegate {
    let window: NSWindow, root = Deck(Ink.border)
    let local = Store()
    var remote: Store?
    var fileClipboard: FileClipboard?
    var promptForPath: (String, String, String, String) -> String? = { inputText($0, $1, help: $2, ok: $3) }
    var confirmDirectoryChange: (String, String, String) -> Bool = { title, detail, action in
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action).keyEquivalent = ""
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        styleDialog(alert)
        return alert.runModal() == .alertFirstButtonReturn
    }
    var confirmRemoteDeletion: (String, String) -> Bool = {
        ask($0, $1, ["永久删除", "取消"], danger: true) == 0
    }
    var confirmTrash: (String, String) -> Bool = {
        ask($0, $1, ["移到废纸篓", "取消"], danger: true) == 0
    }
    var fileBatch: FileBatch?
    var batchStore: Store?
    let stopFileAction = Tool("stop.circle", "停止", "停止当前文件操作", Ink.gold)
    var connecting: Store?
    var activeProfile: SSHProfile?
    var makeFileStore: (SSHProfile) -> Store = { Store(SFTPClient(profile: $0), title: $0.fileTitle) }
    enum Surface { case editor, transfer, assistant }
    let tabs = Tabs(), bottom = TransferPane(), ai = AssistantPanel()
    let nav = DirectoryPanel(remote: false), remotePanel = DirectoryPanel(remote: true)
    var project: Browser { nav.browser }
    var remoteTree: Browser { remotePanel.browser }
    var left: Browser { bottom.left.files }
    var right: Browser { bottom.right.files }
    var allBrowsers: [Browser] { [project, remoteTree, left, right] }
    var navWidth: CGFloat = 225, rightWidth: CGFloat = 302, bottomHeight: CGFloat = 238
    var chatProportion: CGFloat = 0.43
    var terminalExpanded = false
    var navShown = false, sidebarShown = true, terminalShown = true
    private(set) var surface = Surface.editor
    var transferShown: Bool { surface == .transfer }
    var aiShown: Bool { surface == .assistant }
    var hidden = false
    let top: Deck = TopBar(), status = Deck(Ink.frame)
    let modeLine = Deck(Ink.blue), brandDivider = Deck(Ink.edge), actionDivider = Deck(Ink.edge)
    let projectMenu = Tool("", "RepublicIDE", "工作区菜单", Ink.text), brand = NSImageView()
    let topServer = Tool("server.rack", "连接服务器", "站点管理器  ⇧⌘K", Ink.text)
    var toolServer: Tool { topServer }
    let topAI = Tool("sparkles", "AI 对话", "在主界面打开 AI 对话  ⇧⌘A", Ink.violet)
    let gear = Tool("gearshape", "", "设置 · 服务器与节点 / AI 服务 / 外观")
    let toolProject = Tool("sidebar.left", "本地目录", "显示或隐藏本地目录  ⌘1", Ink.text)
    let toolEditor = Tool("chevron.left.forwardslash.chevron.right", "编辑器", "返回代码编辑器  ⌘0", Ink.text)
    let toolTransfer = Tool("arrow.left.arrow.right", "文件传输", "本地与服务器文件传输  ⌘2", Ink.text)
    let toolTerminal = Tool("terminal", "终端", "显示或隐藏终端  ⌘3")
    let toolSidebar = Tool("sidebar.right", "", "显示或隐藏 AI 会话与远程目录  ⌘4")
    let queueLink = Tool("list.bullet", "", "查看传输队列", Ink.sky)
    let sepLeft = Handle(true), sepBottom = Handle(false), sepAI = Handle(true), sepChat = Handle(false)
    let state = Tool("desktopcomputer", "本地", "连接信息", Ink.dim), crumb = label("", 12, Ink.dim),
        position = label("", 12, Ink.dim), type = label("", 12, Ink.dim)
    var notice: DispatchWorkItem?
    var busyActivity = false
    var profiles: [SSHProfile] = []
    var demo = false
    // Preserve the existing preferences domain, keychain services and transfer
    // directories on upgrade. Display strings and the executable use RepublicIDE.
    var profileKey = "KiteDesk.sites.v1"
    var displayName: String { project.folder.isEmpty ? "RepublicIDE" : leaf(project.folder) }
    init(size: NSSize = NSSize(width: 1320, height: 827), testing: Bool = false) {
        demo = testing
        let available = NSScreen.main?.visibleFrame.size ?? size
        let frame =
            testing
            ? size
            : NSSize(
                width: min(size.width, max(950, available.width - 24)),
                height: min(size.height, max(625, available.height - 24)))
        window = NSWindow(
            contentRect: .init(origin: .zero, size: frame),
            styleMask: [.titled, .resizable, .fullSizeContentView, .miniaturizable, .closable], backing: .buffered,
            defer: false)
        super.init()
        DeskTheme.track(window)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Ink.frame
        window.minSize = NSSize(width: 950, height: 625)
        window.title = "RepublicIDE"
        window.delegate = self
        window.contentView = root
        window.center()
        if !testing {
            if let data = UserDefaults.standard.data(forKey: profileKey),
                let sites = try? JSONDecoder().decode([SSHProfile].self, from: data)
            {
                profiles = sites
            }
            let d = UserDefaults.standard
            hidden = d.bool(forKey: "showHidden")
            func dimension(_ key: String, _ fallback: CGFloat, max upper: CGFloat = .greatestFiniteMagnitude)
                -> CGFloat
            {
                guard d.object(forKey: key) != nil else { return fallback }
                let n = CGFloat(d.double(forKey: key))
                return n.isFinite && (0...upper).contains(n) ? n : fallback
            }
            rightWidth = dimension("layout.right", rightWidth)
            navWidth = dimension("navWidth", navWidth)
            bottomHeight = dimension("bottomHeight", bottomHeight)
            chatProportion = dimension("layout.chats", chatProportion, max: 1)
            bottom.ratio = dimension("layout.transfer", bottom.ratio, max: 1)
            window.setFrameAutosaveName("KiteDesk.Main")
        }
        if !testing, let support = kdFM.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            bottom.queue.storageRoot = support.appendingPathComponent("KiteDesk/Transfers", isDirectory: true)
        }
        build()
        events()
        arrange()
        sync()
    }
    func build() {
        root.add(
            top, nav, tabs, bottom, ai, ai.indexView, remotePanel, bottom.terminal,
            status, sepLeft, sepBottom, sepAI, sepChat)
        top.add(
            brand, projectMenu, toolProject, toolEditor, toolTransfer, topAI,
            topServer, toolTerminal, toolSidebar, gear)
        top.add(modeLine, brandDivider, actionDivider)
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            brand.image = NSImage(contentsOf: url)
        } else {
            brand.image = kdSymbol("paperplane.fill", 22)
            brand.contentTintColor = Ink.sky
        }
        brand.imageScaling = .scaleProportionallyUpOrDown
        projectMenu.tail = "chevron.down"
        projectMenu.f = face(14, .medium)
        projectMenu.alignLeft = true
        projectMenu.pad = 5
        topServer.bg = nil
        topServer.tail = "chevron.down"
        topServer.alignLeft = true
        topServer.textColor = Ink.text
        for b in [toolProject, toolEditor, toolTransfer, topAI, toolSidebar, toolTerminal] {
            b.showsActiveFill = false
            b.color = Ink.dim
            b.iconSize = 17
        }
        toolTerminal.showsActiveFill = true
        queueLink.f = WorkType.detail
        toolProject.textColor = Ink.text
        modeLine.isHidden = false
        status.add(state, crumb, position, type, queueLink, stopFileAction)
        stopFileAction.f = WorkType.detail
        stopFileAction.isHidden = true
        stopFileAction.actionBlock = { [weak self] in
            self?.fileBatch?.cancel()
            self?.stopFileAction.isEnabled = false
            self?.crumb.stringValue = "正在停止文件操作…"
        }
        state.iconSize = 14
        state.f = WorkType.detail
        state.alignLeft = true
        queueLink.iconSize = 14
        position.alignment = .right
        type.alignment = .right
        root.arrange = { [weak self] _, _ in self?.arrange() }
        top.arrange = { [weak self] w, h in
            guard let me = self else { return }
            me.brand.place(78, 9, 26, 26)
            let titleWidth = (me.projectMenu.text as NSString).size(withAttributes: [.font: me.projectMenu.f]).width
            let nameWidth = ceil(titleWidth) + 2 * me.projectMenu.pad + 20
            me.projectMenu.place(104, 6, nameWidth, 32)
            me.brandDivider.place(me.projectMenu.frame.maxX + 6, 13, 1, 18)
            me.toolProject.place(me.brandDivider.frame.maxX + 8, 6, 100, 32)
            let x = max(me.toolProject.frame.maxX + 8, floor((w - 309) / 2))
            me.toolEditor.place(x, 6, 90, 32)
            me.toolTransfer.place(x + 98, 6, 109, 32)
            me.topAI.place(x + 215, 6, 94, 32)
            let selected = me.aiShown ? me.topAI : (me.transferShown ? me.toolTransfer : me.toolEditor)
            me.modeLine.place(selected.frame.minX + 12, h - 2, selected.W - 24, 2)
            let serverWidth = max(50, min(148, w - x - 514))
            me.topServer.place(w - 183 - serverWidth, 6, serverWidth, 32)
            me.actionDivider.place(w - 173, 13, 1, 18)
            me.toolTerminal.place(w - 162, 6, 74, 32)
            me.toolSidebar.place(w - 81, 6, 32, 32)
            me.gear.place(w - 43, 6, 32, 32)
        }
        status.arrange = { [weak self] w, h in
            guard let me = self else { return }
            let sw: CGFloat = me.remote == nil ? 78 : 155
            me.state.place(5, 0, sw, h)
            me.crumb.place(sw + 12, 4, w - sw - 386 - (me.stopFileAction.isHidden ? 0 : 72), 18)
            me.stopFileAction.place(w - 442, 1, 68, 22)
            me.queueLink.place(w - 367, 1, 106, 22)
            me.position.place(w - 257, 4, 91, 18)
            me.type.place(w - 158, 4, 143, 18)
        }
    }
    func events() {
        tabs.openFolder.actionBlock = { [weak self] in self?.chooseFolder() }
        projectMenu.actionBlock = { [weak self] in self?.workspaceMenu() }
        topServer.actionBlock = { [weak self] in self?.serverMenu() }
        tabs.connect.actionBlock = topServer.actionBlock
        remotePanel.connect.actionBlock = topServer.actionBlock
        bottom.right.connect.actionBlock = remotePanel.connect.actionBlock
        state.actionBlock = topServer.actionBlock
        gear.actionBlock = { [weak self] in self?.settings() }
        toolProject.actionBlock = { [weak self] in
            self?.navShown.toggle()
            self?.arrange()
        }
        toolSidebar.actionBlock = { [weak self] in
            self?.sidebarShown.toggle()
            self?.arrange()
        }
        toolEditor.actionBlock = { [weak self] in self?.showEditor() }
        toolTransfer.actionBlock = { [weak self] in
            guard let me = self else { return }
            if me.transferShown { me.showEditor() } else { me.showTransfer() }
        }
        toolTerminal.actionBlock = { [weak self] in self?.toggleTerminal() }
        bottom.hide.actionBlock = toolEditor.actionBlock
        queueLink.actionBlock = { [weak self] in self?.showTransfer(mode: 1) }
        bottom.activity = { [weak self] count in
            self?.queueLink.text = count > 0 ? "传输队列  " + String(count) : "传输队列"
            self?.queueLink.color = count > 0 ? Ink.sky : Ink.dim
        }
        // Terminal tabs own their SSH process. SFTP is connected explicitly,
        // even when the selected terminal changes to a different node.
        bottom.terminal.onMaximize = { [weak self] in self?.maximizeTerminal() }
        bottom.terminal.onNew = { [weak self] in self?.terminalMenu() }
        bottom.terminal.onChooseTarget = bottom.terminal.onNew
        bottom.onReconnect = { [weak self] in
            if let p = self?.activeProfile { self?.connect(p) } else { self?.serverMenu() }
        }
        bottom.confirmResume = { [weak self] job in
            self?.reviewDirectory(job.store, job.upload ? "继续上传" : "继续下载", paths: [job.item.path], destination: job.dest) ?? false
        }
        bottom.queue.problem = { [weak self] text in self?.report(text) }
        topAI.actionBlock = { [weak self] in
            guard let me = self else { return }
            if me.aiShown { me.showEditor() } else { me.showChat() }
        }
        ai.onClose = toolEditor.actionBlock
        ai.onExpand = { [weak self] in self?.showChat() }
        ai.projectFolder = { [weak self] in
            guard let self, self.project.store === self.local, self.project.folder.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: self.project.folder, isDirectory: true)
        }
        ai.onContext = { [weak self] in
            guard let b = self?.tabs.current, b.preview == nil else { return nil }
            let sel = b.editor.selectedText
            let label = b.title + (b.pager.map { "（从第 \($0.page.firstLine) 行开始）" } ?? "")
            return (sel.isEmpty ? label : label + "（选区）", sel.isEmpty ? b.editor.text : sel)
        }
        ai.onRemoteDirectory = { [weak self] done in
            guard let me = self, let store = me.remote, me.remoteTree.store === store,
                store.client?.isConnected == true, me.connecting == nil, !me.remoteTree.isLoading,
                me.remoteTree.folder.hasPrefix("/")
            else {
                done(.failure(KError("请先连接文件服务器，等右侧远程目录加载完成后再试。")))
                return
            }
            let path = me.remoteTree.folder, epoch = me.remoteTree.epoch
            let filter = me.remoteTree.filter
            store.load({ fs in try remoteDirectorySnapshot(fs.listing(path), matching: filter) }) { [weak self] result in
                guard let desk = self, desk.remote === store, desk.remoteTree.store === store,
                    desk.connecting == nil, store.client?.isConnected == true, desk.remoteTree.epoch == epoch,
                    desk.remoteTree.folder == path, desk.remoteTree.filter == filter, !desk.remoteTree.isLoading
                else {
                    done(.failure(KError("远程连接或目录已变化，请重新选择当前目录。")))
                    return
                }
                switch result {
                case .success(let snapshot): done(.success(snapshot))
                case .failure: done(.failure(KError("无法读取当前远程目录，请检查连接和目录权限。")))
                }
            }
        }
        ai.onInsert = { [weak self] code in
            guard let b = self?.tabs.current, b.preview == nil else {
                _ = ask("请先打开一个文件", "选择要插入代码的文本文件。")
                return
            }
            self?.showEditor()
            b.editor.insertSnippet(code)
            b.editor.focusEditor()
        }
        nav.title.actionBlock = { [weak self] in self?.chooseFolder() }
        remotePanel.title.actionBlock = topServer.actionBlock
        for panel in [nav, remotePanel] {
            panel.plus.actionBlock = { [weak self, weak panel] in
                guard let me = self, let p = panel else { return }
                let m = workMenu()
                m.option("新建文件", "doc.badge.plus") { me.create(p.browser, false, atSelection: true) }
                m.option("新建文件夹", "folder.badge.plus") { me.create(p.browser, true, atSelection: true) }
                m.pop(p.plus)
            }
            panel.more.actionBlock = { [weak self, weak panel] in
                if let panel = panel { self?.projectOptions(panel) }
            }
        }
        sepLeft.resetSize = { [weak self] in
            self?.navWidth = 225
            self?.arrange()
        }
        sepAI.resetSize = { [weak self] in
            self?.rightWidth = 302
            self?.arrange()
        }
        sepChat.resetSize = { [weak self] in
            self?.chatProportion = 0.43
            self?.arrange()
        }
        sepBottom.resetSize = { [weak self] in
            self?.terminalExpanded = false
            self?.bottomHeight = 238
            self?.arrange()
        }
        sepLeft.move = { [weak self] d in
            guard let me = self else { return }
            let available = me.root.W - (me.sidebarShown ? 2 : 1)
            me.navWidth = min(available, max(0, me.nav.W + d))
            if me.sidebarShown { me.rightWidth = min(me.remotePanel.W, available - me.navWidth) }
            me.arrange()
        }
        sepAI.move = { [weak self] d in
            guard let me = self else { return }
            let available = me.root.W - (me.navShown ? 2 : 1)
            me.rightWidth = min(available, max(0, me.remotePanel.W - d))
            if me.navShown { me.navWidth = min(me.nav.W, available - me.rightWidth) }
            me.arrange()
        }
        sepChat.move = { [weak self] d in
            guard let me = self else { return }
            let height = me.remotePanel.H + me.ai.indexView.H
            guard height > 0 else { return }
            me.chatProportion = max(0, min(1, (me.ai.indexView.H + d) / height))
            me.arrange()
        }
        sepBottom.move = { [weak self] d in
            guard let me = self else { return }
            me.terminalExpanded = false
            me.bottomHeight = min(max(0, me.root.H - 72), max(0, me.bottom.terminal.H - d))
            me.arrange()
        }
        tabs.fileBusy = { [weak self] store in self?.batchStore === store }
        tabs.status = { [weak self] s in self?.message(s) }
        if demo { tabs.confirmRemoteSave = { _ in true } }
        tabs.changed = { [weak self] in self?.syncEditor() }
        tabs.error = { [weak self] s in self?.report(s) }
        tabs.saved = { [weak self] store, _ in self?.refresh(store) }
        for b in allBrowsers {
            b.showHidden = hidden
            b.onChange = { [weak self] in self?.sync() }
            b.onError = { [weak self] text in self?.report(text) }
            b.onMenu = { [weak self] from in self?.fileMenu(from) }
            b.onFileCommand = { [weak self, weak b] command in
                if let b { self?.fileCommand(command, in: b) }
            }
            b.onOpen = { [weak self] n, s in self?.open(n, s) }
            b.onDrop = { [weak self, weak b] from, nodes, folder in
                guard let self, let b else { return false }
                return self.send(from, nodes, droppingIn: b, at: folder)
            }
        }
        nav.more.toolTip = "本地文件操作与目录选项"
        remotePanel.more.toolTip = "远程文件操作与目录选项"
        for side in [bottom.left, bottom.right] {
            side.create.iconName = "ellipsis"
            side.create.toolTip = side.remote ? "新建与管理远程文件" : "新建与管理本地文件"
            side.create.setAccessibilityLabel(side.remote ? "远程文件操作" : "本地文件操作")
            side.create.actionBlock = { [weak self, weak side] in
                guard let self, let side else { return }
                let m = workMenu()
                self.fileOptions(m, side.files)
                m.pop(side.create)
            }
            side.path.actionBlock = { [weak self, weak side] in if let side = side { self?.folderMenu(side) } }
            side.transfer.actionBlock = { [weak self, weak side] in
                guard let b = side?.files else { return }
                self?.send(b, b.selected)
            }
        }
        bottom.queue.didFinish = { [weak self] j in
            guard let me = self else { return }
            let status = j.detail.hasPrefix(j.state.rawValue) ? j.detail : j.state.rawValue + "  " + j.detail
            me.message(j.store.title + "  ·  " + j.item.name + "  ·  " + status)
            if !j.upload { me.refresh(me.local) }
            if j.store === me.remote && !me.bottom.queue.hasRunning && j.store.client?.isConnected == true {
                me.refresh(j.store)
            }
        }
    }
    func showEditor() {
        terminalExpanded = false
        surface = .editor
        arrange()
        tabs.current?.focus()
    }
    func showTransfer(mode: Int = 0) {
        terminalExpanded = false
        surface = .transfer
        bottom.select(mode)
        arrange()
    }
    func showChat() {
        terminalExpanded = false
        surface = .assistant
        arrange()
        ai.focusPrompt()
    }
    func toggleTerminal() {
        terminalExpanded = false
        terminalShown.toggle()
        arrange()
        if terminalShown { bottom.terminal.selected?.screen.focus() }
    }
    func maximizeTerminal() {
        terminalShown = true
        terminalExpanded.toggle()
        arrange()
        root.layoutSubtreeIfNeeded()
        bottom.terminal.selected?.screen.focus()
    }
    func revealTerminal() {
        terminalShown = true
        arrange()
        root.layoutSubtreeIfNeeded()
    }
    func openTerminal(at path: String? = nil, profile: SSHProfile? = nil) {
        revealTerminal()
        if let p = profile ?? activeProfile {
            bottom.terminal.open(p, directory: path)
        } else {
            terminalMenu()
        }
    }
    func arrange() {
        let w = root.W
        let h = root.H
        guard w >= 500, h >= 300 else { return }
        let room = h - 71
        let shellHeight = terminalExpanded ? room - 1 : round(bottomHeight)
        let bh = terminalShown ? min(max(0, shellHeight), max(0, room - 1)) : 0
        bottom.terminal.maximize.iconName =
            terminalExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        bottom.terminal.maximize.toolTip = terminalExpanded ? "还原终端  ⇧⌘↩" : "最大化终端  ⇧⌘↩"
        let eh = max(0, room - (terminalShown ? bh + 1 : 0))
        let available = w - (sidebarShown ? 1 : 0) - (navShown ? 1 : 0)
        let aw = sidebarShown ? min(max(0, round(rightWidth)), available) : 0
        let nw = navShown ? min(max(0, round(navWidth)), available - aw) : 0
        let origin = navShown ? nw + 1 : 0
        let main = available - nw - aw
        let topY: CGFloat = 45
        nav.isHidden = !navShown
        ai.isHidden = !aiShown
        tabs.isHidden = surface != .editor
        tabs.showPreview(surface == .editor && !terminalExpanded && main > 0 && eh > 0)
        bottom.isHidden = !transferShown
        bottom.terminal.isHidden = !terminalShown
        remotePanel.isHidden = !sidebarShown
        ai.indexView.isHidden = !sidebarShown
        sepAI.isHidden = !sidebarShown
        sepChat.isHidden = !sidebarShown
        sepLeft.isHidden = !navShown
        sepBottom.isHidden = !terminalShown
        toolProject.active = navShown
        toolTerminal.active = terminalShown
        toolSidebar.active = sidebarShown
        toolEditor.active = surface == .editor
        toolTransfer.active = transferShown
        topAI.active = aiShown
        for item in [toolEditor, toolTransfer, topAI] {
            item.textColor = item.active ? Ink.text : Ink.dim
            item.f = item.active ? WorkType.heading : WorkType.body
        }
        top.needsLayout = true
        top.place(0, 0, w, 44)
        status.place(0, h - 25, w, 25)
        if navShown {
            nav.place(0, topY, nw, eh)
            // Separate hit regions even when the two dividers touch.
            let leftHit = max(0, min(nw - 3, w - (sidebarShown ? 14 : 7)))
            sepLeft.place(leftHit, topY, 7, eh)
        }
        if sidebarShown {
            let ch = round(max(0, eh - 1) * chatProportion)
            ai.indexView.place(w - aw, topY, aw, ch)
            remotePanel.place(w - aw, topY + ch + 1, aw, eh - ch - 1)
            let rightHit = min(w - 7, max(navShown ? sepLeft.frame.maxX : 0, w - aw - 4))
            sepAI.place(rightHit, topY, 7, eh)
            sepChat.place(w - aw, topY + max(0, min(eh - 7, ch - 3)), aw, min(7, eh))
        }
        switch surface {
        case .editor: tabs.place(origin, topY, main, eh)
        case .transfer: bottom.place(origin, topY, main, eh)
        case .assistant: ai.place(origin, topY, main, eh)
        }
        if terminalShown {
            let terminalY = topY + eh + 1
            bottom.terminal.place(0, terminalY, w, bh)
            sepBottom.place(0, min(h - 33, max(topY, terminalY - 4)), w, 7)
        }
        if let first = window.firstResponder as? NSView, first.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(nil)
        }
        syncEditor()
    }
    func sync() {
        projectMenu.toolTip = project.folder
        window.title = project.folder.isEmpty ? "RepublicIDE" : displayName + " — RepublicIDE"
        topServer.text = connecting.map { $0.nodeLabel + " · 连接中…" } ?? remote?.title ?? "连接服务器"
        let hint = connecting.map { "正在连接 " + $0.nodeLabel }
        remotePanel.hint.stringValue = hint ?? "尚未连接服务器"
        bottom.right.offlineTitle.stringValue = hint ?? "连接远程目录"
        for button in [remotePanel.connect, bottom.right.connect] {
            button.text = connecting != nil ? "取消连接" : "连接服务器"
            button.toolTip = button.text
        }
        topServer.color = remote == nil ? Ink.dim : Ink.green
        state.iconSize = remote == nil ? 14 : 9
        state.iconName = remote == nil ? "desktopcomputer" : "circle.fill"
        state.text = remote.map { "SFTP · " + $0.title } ?? "本地"
        state.color = remote == nil ? Ink.dim : Ink.green
        nav.sync()
        remotePanel.sync()
        bottom.left.sync()
        bottom.right.sync()
        bottom.terminal.defaultProfile = remote == nil ? nil : activeProfile
        bottom.terminal.defaultDirectory = right.store === remote && !right.folder.isEmpty ? right.folder : nil
        bottom.update()
        syncEditor()
    }
    func syncEditor() {
        let open = tabs.current
        project.openFile = open?.store === project.store ? open?.path : nil
        remoteTree.openFile = open?.store === remoteTree.store ? open?.path : nil
        if surface != .editor {
            position.stringValue = ""
            type.stringValue = transferShown ? "文件传输" : "AI 对话"
            if notice == nil && fileBatch == nil {
                crumb.stringValue =
                    transferShown
                    ? "本地目录    ⇄    " + (remote?.title ?? "远程目录")
                    : (tabs.current.map { "当前文件    ·    " + $0.title } ?? "AI 对话")
            }
            crumb.toolTip = nil
        } else if let b = tabs.current {
            position.stringValue = b.preview == nil ? "\(b.row) : \(b.col)" : "只读预览"
            let ext = Node(b.path).ext
            let lan =
                [
                    "py": "Python", "r": "R", "md": "Markdown", "sh": "Shell", "slurm": "Slurm", "yaml": "YAML",
                    "yml": "YAML", "js": "JavaScript",
                ][ext] ?? ext.uppercased()
            type.stringValue = b.preview == nil ? "UTF-8   ·   " + lan : lan
            window.isDocumentEdited = b.dirty
            if notice == nil && fileBatch == nil {
                let prefix =
                    b.store.remote
                    ? b.store.title
                    : (project.store === b.store && b.path.hasPrefix(project.folder + "/") ? displayName : "本地")
                let subfolder = leaf(parentOf(b.path))
                crumb.stringValue =
                    prefix + (subfolder == prefix ? "" : "    ›    " + subfolder) + "    ›    " + b.title
            }
            crumb.toolTip = b.path
        } else {
            if notice == nil && fileBatch == nil { crumb.stringValue = project.folder }
            position.stringValue = ""
            type.stringValue = "RepublicIDE"
            window.isDocumentEdited = false
        }
        status.needsLayout = true
    }
    func message(_ s: String) {
        bottom.record(s)
        notice?.cancel()
        crumb.stringValue = s
        crumb.textColor = Ink.sky
        notice = DispatchWorkItem { [weak self] in
            self?.notice = nil
            self?.crumb.textColor = Ink.dim
            self?.sync()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: notice!)
    }
    func report(_ s: String) {
        message(s)
        if demo { print("ERROR", s) } else { _ = ask("操作未完成", s) }
    }
    func refresh(_ s: Store) { for b in allBrowsers where b.store === s { b.refresh() } }
    func showFilter() {
        if transferShown {
            if bottom.mode != 0 { bottom.select(0) }
            let active = window.firstResponder as? NSView
            let remoteFocus =
                active?.isDescendant(of: bottom.right) == true || bottom.right.locator.field.currentEditor() != nil
            (remoteFocus ? bottom.right : bottom.left).locator.focus()
        } else if remote != nil && (tabs.current?.store.remote == true || !navShown) {
            sidebarShown = true
            arrange()
            remotePanel.locator.focus()
        } else {
            navShown = true
            arrange()
            nav.locator.focus()
        }
    }
    func stopAllowed() -> Bool {
        guard tabs.commitCurrentEdit() else { return false }
        if fileBatch != nil {
            message("请先停止文件操作，或等待操作完成。")
            return false
        }
        if tabs.buffers.contains(where: { $0.saving }) {
            message("请等待文件保存完成")
            return false
        }
        let dirty = tabs.buffers.filter { $0.dirty }.map { $0.title }
        let moving = bottom.queue.hasRunning
        let shells = bottom.terminal.hasLive
        if !dirty.isEmpty || moving || shells {
            var notes = [String]()
            if !dirty.isEmpty { notes.append("未保存的文件  " + dirty.joined(separator: "、")) }
            if moving { notes.append("未完成传输会保留断点，重新连接原站点后可继续。") }
            if shells { notes.append("SSH 终端会关闭，前台命令可能中断。") }
            let action = !dirty.isEmpty ? "放弃更改并退出" : (moving ? "保留断点并退出" : "关闭终端并退出")
            if ask("退出 RepublicIDE？", notes.joined(separator: "\n"), [action, "返回"], danger: true) != 0 {
                return false
            }
        }
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !stopAllowed() { return false }
        busyActivity = true
        return true
    }
    func finish() {
        for b in tabs.buffers { b.preview?.close() }
        ai.shutdown()
        bottom.queue.pauseAll()
        bottom.terminal.stopAll()
        remote?.client?.close()
        connecting?.client?.close()
        if !demo {
            let d = UserDefaults.standard
            d.set(hidden, forKey: "showHidden")
            d.set(Double(navWidth), forKey: "navWidth")
            d.set(Double(rightWidth), forKey: "layout.right")
            d.set(Double(bottomHeight), forKey: "bottomHeight")
            d.set(Double(chatProportion), forKey: "layout.chats")
            d.set(Double(bottom.ratio), forKey: "layout.transfer")
        }
    }
}
