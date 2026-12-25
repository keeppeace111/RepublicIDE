import AppKit

extension SSHProfile {
    // Put the hostname first so it remains visible in the narrow toolbar.
    var fileTitle: String { name.isEmpty || name == host ? host : host + "  ·  " + name }

    func containsFileNode(_ site: SSHProfile) -> Bool {
        sftpNodes.contains { forNode($0) == site }
    }
}

extension Desk {
    private func terminalPath(_ p: SSHProfile) -> String? {
        if p.folder.isEmpty || p.folder == "~" || p.folder == "." { return nil }
        if p.folder.hasPrefix("~/") { return String(p.folder.dropFirst(2)) }
        return p.folder
    }

    private var currentRemotePath: String? {
        let visible = transferShown ? right : remoteTree
        let other = transferShown ? remoteTree : right
        if !visible.folder.isEmpty { return visible.folder }
        return other.folder.isEmpty ? nil : other.folder
    }

    func terminalMenu() {
        let panel = bottom.terminal
        if profiles.isEmpty && remote == nil && panel.selected == nil {
            siteForm(terminalOnly: true)
            return
        }
        let menu = workMenu()
        if remote != nil, let current = activeProfile {
            let currentPath = currentRemotePath ?? terminalPath(current)
            menu.option("当前目录  ·  " + current.name, "folder") {
                self.openTerminal(at: currentPath, profile: current)
            }.toolTip = currentPath
        }
        if let prior = panel.selected {
            menu.option("再次打开  ·  " + prior.site.name, "plus.rectangle.on.rectangle") {
                self.openTerminal(at: prior.directory, profile: prior.site)
            }.toolTip = prior.label + "  ·  " + (prior.directory ?? "~")
        }
        for p in profiles {
            if menu.numberOfItems != 0 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: p.name + "   ·   \(p.nodes.count) 个节点"))
            menu.option(p.name + "   ·   " + p.host, "server.rack") {
                self.openTerminal(at: self.terminalPath(p), profile: p)
            }
            for node in p.nodes {
                let endpoint = p.forNode(node)
                let route = node.viaGateway ? "网关 → SSH" : (node.viaHost ? "登录机跳转" : "直连")
                let title = node.name == node.host ? node.host : node.name + "   ·   " + node.host
                menu.option(title + "   ·   " + route, "cpu") {
                    self.openTerminal(at: self.terminalPath(endpoint), profile: endpoint)
                }.toolTip =
                    node.viaGateway
                    ? "先登录 " + p.host + "，再连接 " + node.host + "。已保存的 SSH 密码可自动填入。"
                    : endpoint.terminalLabel
            }
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.option("添加服务器并新建终端…", "plus") { self.siteForm(terminalOnly: true) }
        menu.option("管理服务器和节点…", "slider.horizontal.3") { self.serverSettings() }
        menu.pop(panel.chooseTarget)
    }

    func serverMenu(_ fromRail: Bool = false, terminalOnly: Bool = false) {
        if terminalOnly {
            terminalMenu()
            return
        }
        if connecting != nil {
            cancelFileConnection()
            message("已取消连接")
            return
        }
        if remote == nil && profiles.isEmpty {
            siteForm()
            return
        }
        fileConnectionMenu().pop(topServer)
    }

    // Used both by the server menu and immediately after “保存并选节点”.
    // Only actual file destinations receive an action. Login hosts are headings.
    func fileConnectionMenu(only saved: SSHProfile? = nil) -> NSMenu {
        let menu = workMenu()
        if saved == nil, let s = remote {
            menu.option("新建终端  ·  " + s.title, "terminal") {
                self.openTerminal(at: self.currentRemotePath)
            }
            if let current = activeProfile {
                menu.option("重新连接 SFTP", "arrow.clockwise") { self.connect(current) }
            }
            menu.option("断开 SFTP  ·  " + s.title, "eject") { _ = self.disconnect() }
            menu.addItem(.separator())
        }
        if saved == nil, let tab = bottom.terminal.selected, !tab.ended, tab.site != activeProfile,
            profiles.contains(where: { $0.containsFileNode(tab.site) })
        {
            menu.option("连接当前终端的节点  ·  " + tab.site.fileTitle, "terminal") { [site = tab.site] in
                self.connect(site)
            }
            menu.addItem(.separator())
        }
        for p in saved.map({ [$0] }) ?? profiles {
            let nodes = p.sftpNodes
            if p.isLoginOnly || !nodes.isEmpty {
                let note = p.isLoginOnly ? "选择文件节点" : "连接远程文件"
                menu.addItem(.sectionHeader(title: p.name + "   ·   " + note))
            }
            if !p.isLoginOnly { addFileTarget(p, to: menu, icon: "server.rack") }
            for node in nodes {
                let route = node.viaGateway ? "经网关" : (node.viaHost ? "登录机跳转" : "直连")
                addFileTarget(p.forNode(node), to: menu, icon: "cpu", route: route)
            }
            if p.isLoginOnly && nodes.isEmpty {
                menu.option("添加计算节点…", "plus") { self.siteForm(p) }
            }
            if saved == nil && (p.isLoginOnly || !nodes.isEmpty) { menu.addItem(.separator()) }
        }
        if saved != nil { return menu }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        menu.option("新增服务器…", "plus") { self.siteForm() }
        menu.option("服务器设置…", "slider.horizontal.3") { self.serverSettings() }
        return menu
    }

    private func addFileTarget(_ target: SSHProfile, to menu: NSMenu, icon: String, route: String? = nil) {
        let text = target.fileTitle + (route.map { "   ·   " + $0 } ?? "")
        let item = menu.option(text, icon) {
            if self.activeProfile == target && self.remote?.client?.isConnected == true {
                self.message("正在浏览 " + target.fileTitle)
                return
            }
            self.connect(target)
        }
        item.toolTip = "浏览和传输文件  ·  " + target.terminalLabel
        if activeProfile == target && remote?.client?.isConnected == true { item.state = .on }
    }

    func saveSites() {
        if !demo { UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: profileKey) }
    }

    func serverSettings() {
        let current = activeProfile.flatMap { site in profiles.first { $0 == site || $0.containsFileNode(site) } }
        siteForm(current ?? profiles.first { $0.name == activeProfile?.name } ?? profiles.first)
    }

    func siteForm(_ p: SSHProfile? = nil, terminalOnly: Bool = false) {
        let editor = ServerSettingsPanel(
            profiles: profiles,
            editing: p.flatMap { profiles.firstIndex(of: $0) }, allowKeychain: !demo, terminalOnly: terminalOnly)
        editor.onProfilesChanged = { [weak self] saved in
            self?.profiles = saved
            self?.saveSites()
        }
        guard let saved = editor.present() else { return }
        if saved.connect {
            if terminalOnly {
                openTerminal(at: terminalPath(saved.profile), profile: saved.profile)
            } else if saved.profile.isLoginOnly {
                fileConnectionMenu(only: saved.profile).pop(topServer)
            } else {
                connect(saved.profile)
            }
        } else {
            message("已保存服务器 " + saved.profile.name + "  ·  " + String(saved.profile.nodes.count) + " 个节点")
        }
    }

    func connect(_ p: SSHProfile) {
        guard !p.isLoginOnly else {
            message("此服务器仅用于登录。请选择计算节点浏览和传输文件。")
            return
        }
        start(makeFileStore(p), profile: p)
    }
    private func cancelFileConnection() {
        guard let pending = connecting else { return }
        connecting = nil
        pending.client?.close()
        sync()
    }
    func start(_ fs: Store, profile: SSHProfile) {
        // Keep the current directory and queue until the new file session succeeds.
        guard !profile.isLoginOnly, connecting == nil, canLeaveFileSite() else {
            fs.client?.close()
            return
        }
        connecting = fs
        sync()
        message("正在连接 " + fs.title + "，点击顶部连接按钮可取消")
        fs.load({ s -> String in
            guard let c = s.client else { throw KError("此站点没有 SSH 配置") }
            let path = try c.connect()
            guard let n = try s.stat(path), n.dir else { throw KError("远程起始路径无效") }
            return path
        }) { [weak self] res in
            guard let me = self, me.connecting === fs else {
                fs.client?.close()
                return
            }
            me.connecting = nil
            do {
                let p = try res.get()
                guard me.disconnect() else {
                    fs.client?.close()
                    me.sync()
                    return
                }
                me.remote = fs
                me.activeProfile = profile
                me.right.navigate(p, using: fs)
                me.remoteTree.navigate(p, using: fs)
                do { try me.bottom.queue.bind(fs, profile: profile) } catch {
                    me.report("无法读取断点队列。" + error.localizedDescription)
                }
                let pending = me.bottom.queue.jobs.count
                if pending > 0 { me.showTransfer(mode: 1) }
                me.arrange()
                me.message(
                    "已连接 " + fs.title + (pending > 0 ? "  ·  已找回 " + String(pending) + " 个任务，选择后点继续" : "  ·  " + p))
            } catch {
                fs.client?.close()
                let text = "无法连接 " + fs.title + "。" + error.localizedDescription
                me.report(text)
            }
            me.sync()
        }
    }
    private func canLeaveFileSite() -> Bool {
        guard let fs = remote else { return true }
        if batchStore === fs || !tabs.opening.isEmpty {
            message("请先停止远程操作，或等待文件操作完成。")
            return false
        }
        if bottom.queue.hasRunning {
            report("请先在队列中暂停传输，或等待任务结束。")
            return false
        }
        if tabs.current?.store === fs, !tabs.commitCurrentEdit() { return false }
        let related = tabs.buffers.filter { $0.store === fs }
        if related.contains(where: { $0.dirty || $0.saving }) {
            report("远程文件还有改动。请先保存，或另存为本地副本并关闭标签。")
            return false
        }
        return true
    }
    @discardableResult func disconnect() -> Bool {
        cancelFileConnection()
        guard let fs = remote else { return true }
        guard canLeaveFileSite() else { return false }
        bottom.queue.unbind()
        for b in tabs.buffers.filter({ $0.store === fs }) { tabs.close(b, force: true) }
        if fileClipboard?.store === fs { setFileClipboard(nil) }
        remote = nil
        activeProfile = nil
        fs.client?.close()
        right.reset()
        remoteTree.reset()
        sync()
        message("已断开 " + fs.title)
        return true
    }
}
