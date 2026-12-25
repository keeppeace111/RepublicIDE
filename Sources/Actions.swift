import AppKit

extension Desk {
    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "打开项目"
        if p.runModal() == .OK, let url = p.url { openFolder(url.path) }
    }
    func openFolder(_ path: String, sample: Bool = false, reveal: Bool = true) {
        project.navigate(path, using: local, expand: sample ? ["scripts", "data"] : [])
        left.navigate(path, using: local)
        if !demo && !sample { UserDefaults.standard.set(path, forKey: "projectPath") }
        if reveal { navShown = true }
        arrange()
    }
    func chooseFile() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        if p.runModal() == .OK {
            showEditor()
            for u in p.urls { tabs.open(u.path, store: local) }
        }
    }
    func workspaceMenu() {
        let m = workMenu()
        m.option("打开本地目录…", "folder") { self.chooseFolder() }
        m.option("打开本地文件…", "doc") { self.chooseFile() }
        if !left.folder.isEmpty { m.option("在左栏显示传输中的本地目录", "desktopcomputer") { self.useBrowser(self.left) } }
        if remote != nil {
            m.option("在右栏显示传输中的远程目录", "server.rack") { self.useBrowser(self.right) }
        } else {
            m.option("连接服务器…", "server.rack") { self.serverMenu() }
        }
        m.addItem(.separator())
        m.option("打开示例项目", "shippingbox") { self.loadExample(reveal: true) }
        m.pop(projectMenu)
    }
    func useBrowser(_ b: Browser) {
        guard let fs = b.store else { return }
        setRoot(b.folder, store: fs)
    }
    func setRoot(_ folder: String, store fs: Store) {
        if fs.remote {
            sidebarShown = true
            remoteTree.navigate(folder, using: fs)
        } else {
            navShown = true
            project.navigate(folder, using: local)
        }
        arrange()
    }
    func projectOptions(_ panel: DirectoryPanel) {
        let b = panel.browser
        let m = workMenu()
        fileOptions(m, b)
        m.addItem(.separator())
        m.option("跳转到目录…", "arrow.turn.down.right") { self.jumpFolder(b) }
        m.option("返回上级目录", "arrow.up") { b.parent() }
        if panel.isRemote {
            m.option("在此目录打开终端", "terminal") { self.openTerminal(at: b.folder) }
        } else {
            m.option("打开本地目录…", "folder") { self.chooseFolder() }
        }
        m.option("在文件传输中显示", "arrow.left.arrow.right") {
            let dest = panel.isRemote ? self.right : self.left
            dest.navigate(b.folder, using: b.store)
            self.showTransfer()
        }
        m.option("显示隐藏文件", "eye") { self.toggleHidden() }.state = hidden ? .on : .off
        m.option("折叠全部", "arrow.down.right.and.arrow.up.left") {
            b.openPaths = [b.folder]
            b.flatten()
        }
        m.pop(panel.more)
    }
    func toggleHidden() {
        hidden.toggle()
        for b in allBrowsers {
            b.showHidden = hidden
            b.flatten()
        }
    }
    func appearanceMenu() -> NSMenu {
        let menu = workMenu("外观")
        for mode in DeskTheme.allCases {
            let icon = mode == .dark ? "moon" : mode == .light ? "sun.max" : "circle.lefthalf.filled"
            let item = menu.option(mode.title, icon) { [weak self] in
                guard let self else { return }
                mode.apply(to: .shared, saveTo: self.demo ? nil : .standard)
            }
            item.state = mode == DeskTheme.current ? .on : .off
        }
        return menu
    }
    func settings() {
        let m = workMenu()
        m.option("服务器与节点…", "server.rack") { self.serverSettings() }
        m.option("AI 账号与模型…", "sparkles") { self.ai.showSettings() }
        let appearance = NSMenuItem()
        appearance.title = "外观"
        appearance.image = kdSymbol("circle.lefthalf.filled")
        appearance.submenu = appearanceMenu()
        m.addItem(appearance)
        m.option("字体大小与颜色…", "textformat.size") { self.typeSettings() }
        m.addItem(.separator())
        m.option("显示隐藏文件", "eye") { self.toggleHidden() }.state = hidden ? .on : .off
        m.option("重置窗口布局", "rectangle.3.group") {
            self.sidebarShown = true
            self.navShown = false
            self.terminalShown = true
            self.rightWidth = 302
            self.navWidth = 225
            self.bottomHeight = 238
            self.chatProportion = 0.43
            self.bottom.ratio = 0.50
            self.bottom.needsLayout = true
            self.showEditor()
        }
        m.option("使用说明", "questionmark.circle") { self.guide() }
        m.pop(gear)
    }
    func guide() {
        if let url = Bundle.main.url(forResource: "使用说明", withExtension: "txt") {
            NSWorkspace.shared.open(url)
        } else {
            _ = ask("RepublicIDE", "⇧⌘O 打开目录，⇧⌘K 连接服务器，⌘2 切换双栏传输，⌘3 打开远程终端，⇧⌘A 打开 AI 助手。")
        }
    }
    func folderMenu(_ side: SideFiles) {
        let b = side.files
        guard let s = b.store else {
            serverMenu()
            return
        }
        let m = workMenu()
        m.option("输入目录路径…", "arrow.turn.down.right") { self.jumpFolder(b) }
        if !s.remote {
            m.option("选择本地目录…", "folder") {
                let p = NSOpenPanel()
                p.canChooseFiles = false
                p.canChooseDirectories = true
                if p.runModal() == .OK, let url = p.url { b.navigate(url.path) }
            }
        }
        if s.remote { m.option("在此目录打开终端", "terminal") { self.openTerminal(at: b.folder) } }
        m.option(s.remote ? "在右侧远程目录中显示" : "在左侧本地目录中显示", s.remote ? "sidebar.right" : "sidebar.left") {
            self.useBrowser(b)
        }
        let tree = s.remote ? remoteTree : project
        if tree.store === s { m.option("转到侧栏根目录", "folder") { b.navigate(tree.folder) } }
        m.option("复制路径", "doc.on.doc") { copyValue(b.folder) }
        m.option("显示隐藏文件", "eye") { self.toggleHidden() }.state = hidden ? .on : .off
        if s.remote {
            m.addItem(.separator())
            m.option("站点管理…", "server.rack") { self.serverMenu() }
        }
        m.pop(side.path)
    }
    func jumpFolder(_ b: Browser) {
        guard let s = b.store, let path = inputText("前往目录", b.folder, help: "支持绝对路径和相对于当前目录的路径。", ok: "前往"),
            !path.isEmpty
        else { return }
        var target = path
        if path == "~" || path.hasPrefix("~/") {
            target =
                s.remote ? (path == "~" ? "." : String(path.dropFirst(2))) : (path as NSString).expandingTildeInPath
        } else if !path.hasPrefix("/") {
            target = mergePath(b.folder, path)
        }
        b.navigate(target)
    }
    func fileMenu(_ b: Browser) -> NSMenu? {
        guard let s = b.store else { return nil }
        let m = workMenu()
        let items = b.selected
        if s.remote {
            let dir = items.first.map { $0.dir ? $0.path : parentOf($0.path) } ?? b.folder
            m.option("在此目录打开终端", "terminal") { self.openTerminal(at: dir) }
        }
        if let n = items.first, items.count == 1 {
            m.option(n.dir ? "展开或进入" : "打开", n.dir ? "folder.open" : "doc") { b.activate() }
            if n.dir {
                m.option("设为侧栏根目录", s.remote ? "sidebar.right" : "sidebar.left") { self.setRoot(n.path, store: s) }
                m.option("在文件传输中显示", "arrow.left.arrow.right") {
                    (s.remote ? self.right : self.left).navigate(n.path, using: s)
                    self.showTransfer()
                }
            }
            if !s.remote {
                m.option("在访达中显示", "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: n.path)])
                }
            }
            m.option("复制路径", "doc.on.doc") { copyValue(n.path) }
        }
        if !items.isEmpty && items.allSatisfy({ $0.path != b.folder }) {
            if remote != nil {
                let dest = s.remote ? left.folder : right.folder
                let op = (s.remote ? "下载到  " : "上传到  ") + leaf(dest)
                m.option(op, s.remote ? "arrow.down.to.line" : "arrow.up.to.line") {
                    self.send(b, items)
                }
            }
        }
        if m.items.last?.isSeparatorItem == false { m.addItem(.separator()) }
        fileOptions(m, b)
        m.option("前往目录…", "arrow.turn.down.right") { self.jumpFolder(b) }
        m.option("刷新", "arrow.clockwise") { b.refresh() }
        return m
    }
    func open(_ node: Node, _ s: Store) {
        if node.link {
            s.load({ fs -> Node in
                let p = try fs.resolve(node.path)
                guard let n = try fs.stat(p) else { throw KError("链接目标不存在") }
                return n
            }) { r in
                do {
                    let n = try r.get()
                    if n.dir {
                        (s.remote ? self.right : self.left).navigate(n.path)
                        self.showTransfer()
                    } else {
                        self.showEditor()
                        self.tabs.open(n.path, store: s)
                    }
                } catch { self.report(error.localizedDescription) }
            }
        } else {
            showEditor()
            tabs.open(node.path, store: s)
        }
    }
    func create(_ b: Browser, _ dir: Bool, atSelection: Bool = false) {
        guard let s = b.store else { return }
        if batchStore === s {
            message("请等待文件操作完成")
            return
        }
        var base = b.folder
        if atSelection, b.selected.count == 1, let n = b.selected.first { base = n.dir ? n.path : parentOf(n.path) }
        guard let name = promptForPath(dir ? "新建文件夹" : "新建文件", dir ? "新目录" : "untitled.py", base, "创建") else {
            return
        }
        guard validName(name) else {
            report("请填写有效的文件名")
            return
        }
        let path = mergePath(base, name)
        guard reviewDirectory(s, dir ? "新建文件夹" : "新建文件", paths: [path]), b.store === s else { return }
        if b.tree { b.openPaths.insert(base) }
        let parent = base
        perform(
            s,
            action: { fs in
                if try fs.resolve(parent) != parent { throw KError("目录位置已改变，请刷新后重试。") }
                if dir { try fs.mkdir(path) } else { try fs.write(Data(), path, overwrite: false) }
            }
        ) {
            if s.remote && s !== self.remote { return }
            self.message("已创建 " + path)
            if !dir {
                self.showEditor()
                self.tabs.open(path, store: s)
            }
        }
    }
    func perform(_ s: Store, action: @escaping (Store) throws -> Void, done: @escaping () -> Void) {
        s.load(action) { r in
            do {
                try r.get()
                self.refresh(s)
                done()
            } catch { self.report(error.localizedDescription) }
        }
    }
    func affected(_ n: Node, _ s: Store) -> [Buffer] {
        tabs.buffers.filter { $0.store === s && ($0.path == n.path || $0.path.hasPrefix(n.path + "/")) }
    }
    /// Button transfers use the opposite transfer panel. Drag transfers use
    /// the exact path shown under the pointer, without replacing the editor.
    @discardableResult func send(
        _ b: Browser, _ nodes: [Node], droppingIn receiver: Browser? = nil, at path: String? = nil
    ) -> Bool {
        guard fileBatch == nil else {
            message("请等待文件操作完成")
            return false
        }
        guard let from = b.store, let site = remote, site.client?.isConnected == true,
            from === local || from === site
        else {
            message("请先连接远程目录")
            return false
        }
        let target = receiver ?? (from.remote ? left : right)
        let dest = path ?? target.folder
        let expected = from.remote ? local : site
        guard target.store === expected, dest.hasPrefix("/"), !target.isLoading,
            insidePath(dest, target.folder), !target.folder.isEmpty
        else {
            message("目标目录已变化或正在读取，请稍后重试")
            return false
        }
        let selected = topNodes(nodes)
        guard !selected.isEmpty, selected.allSatisfy({ $0.path != "/" && validName($0.name) }) else {
            message("请先选择文件或文件夹")
            return false
        }
        let verb = from.remote ? "下载" : "上传"
        let folderTransfer = selected.contains { $0.dir && !$0.link }
        let submit = { [weak self, weak b, weak target] () -> Bool in
            guard let self, let b, let target, b.store === from, target.store === expected,
                self.remote === site, self.fileBatch == nil
            else { return false }
            let note = folderTransfer ? "包含隐藏文件，跳过符号链接。同名文件夹会合并，源文件保留。" : ""
            guard self.reviewDirectory(site, verb, paths: selected.map(\.path), destination: dest, note: note) else { return false }
            guard b.store === from, target.store === expected, self.remote === site else { return false }
            let added = self.bottom.queue.add(selected, upload: !from.remote, dir: dest, store: site)
            guard added > 0 else {
                self.message("没有新增任务，请查看传输队列")
                return false
            }
            if target.tree { target.openPaths.insert(dest) }
            if receiver == nil && (!self.transferShown || self.bottom.mode == 2) { self.showTransfer() }
            self.message("已加入\(verb)队列  ·  \(added) 项  →  " + dest)
            return true
        }
        // End AppKit drag tracking before presenting a transfer confirmation.
        if receiver != nil && !demo {
            kdAsync { _ = submit() }
            return true
        }
        return submit()
    }
}
