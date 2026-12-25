#if SFTP_TEST
    import AppKit

    @main
    enum ServerSettingsTest {
        @MainActor
        static func main() throws {
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            let previews = CommandLine.arguments.contains("--preview")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 856, height: 552), styleMask: [.borderless],
                backing: .buffered, defer: false)
            func show(_ view: NSView, _ name: String) throws {
                window.contentView = nil
                window.setContentSize(view.frame.size)
                window.contentView = view
                window.makeFirstResponder(nil)
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    fatalError("Offscreen render failed")
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                if previews {
                    let url = URL(fileURLWithPath: ".build/" + name + ".png")
                    try rep.representation(using: .png, properties: [:])!.write(to: url)
                }
            }
            func expectError(_ action: () throws -> Void) {
                do {
                    try action()
                    fatalError("Invalid server form was accepted")
                } catch {}
            }
            let legacy = Data(
                #"{"name":"演示服务器","host":"server.example","user":"demo","folder":"~","port":22}"#.utf8)
            let previous = try JSONDecoder().decode(SSHProfile.self, from: legacy)
            precondition(previous.nodes.isEmpty)
            try checkScope(previous)
            let form = ServerSettingsPanel(profiles: [previous], editing: nil)
            let f = form.fields
            precondition(f.user.stringValue.isEmpty && !f.changed && form.loginOnly.state == .off)
            let legacyForm = ServerSettingsPanel(profiles: [previous], editing: 0)
            precondition(legacyForm.fields.user.stringValue == "demo")
            expectError { _ = try form.persist() }
            f.nameBox.stringValue = previous.name
            f.user.stringValue = "demo"
            f.host.stringValue = "login.example"
            f.port.stringValue = "65536"
            expectError { _ = try form.persist() }
            f.port.stringValue = "22"
            expectError { _ = try form.persist() }
            f.nameBox.stringValue = "计算集群"
            f.folder.stringValue = "/home/demo"
            f.password.stringValue = "temporary-fake"
            f.user.stringValue = ""
            expectError { _ = try form.persist() }
            f.user.stringValue = "demo"
            let nodeForm = ServerNodePanel(
                parent: try f.profile(), node: nil, secret: "", remove: false, allowKeychain: false)
            nodeForm.fields.nameBox.stringValue = "计算节点 01"
            nodeForm.fields.host.stringValue = "login.example"
            nodeForm.fields.port.stringValue = "22"
            expectError { _ = try nodeForm.readNode() }
            nodeForm.fields.host.stringValue = "node01"
            nodeForm.fields.port.stringValue = ""
            let jump = try nodeForm.readNode()
            form.stageNode(jump, secret: "node-secret")
            let endpoint = SSHNode(name: "计算节点 02", host: "192.0.2.12", user: "tester", port: 2222, viaHost: false)
            form.stageNode(endpoint)
            let saved = try form.persist()
            precondition(saved.nodes.count == 2 && form.profiles.count == 2)
            precondition(!saved.isLoginOnly && form.loginOnly.state == .off)
            precondition(SSHPasswords.has(saved) && SSHPasswords.has(saved.forNode(jump)))
            precondition(!SSHPasswords.has(saved.forNode(endpoint)))
            let data = try JSONEncoder().encode(saved)
            let encoded = String(decoding: data, as: UTF8.self)
            precondition(!encoded.contains("temporary-fake") && !encoded.contains("node-secret"))
            var alias = saved
            alias.name = "另一个配置"
            let shared = ServerSettingsPanel(profiles: [saved, alias], editing: 0)
            shared.fields.forget.state = .on
            shared.fields.host.stringValue = "moved.example"
            expectError { _ = try shared.persist() }
            precondition(SSHPasswords.has(alias))
            let edit = ServerSettingsPanel(profiles: form.profiles, editing: 1)
            edit.stageNode(jump, erase: true)
            edit.fields.forget.state = .on
            _ = try edit.persist()
            precondition(!SSHPasswords.has(saved) && !SSHPasswords.has(saved.forNode(jump)))
            var copy = saved
            copy.nodes.append(SSHNode(name: "计算节点 03", host: "node03", port: 22, sharePassword: true))
            let display = ServerSettingsPanel(profiles: [copy, previous], editing: 0, allowKeychain: false)
            try show(display, "servers")
            let previousRow = display.serverRows.subviews[1] as! Tool
            let location = previousRow.convert(NSPoint(x: 62, y: 15), to: display.superview)
            let target = display.hitTest(location)
            precondition(target === previousRow, "Server row title blocked clicks")
            previousRow.actionBlock?()
            precondition(display.editing == 1 && display.fields.nameBox.stringValue == previous.name)
            let nodeEditor = ServerNodePanel(
                parent: copy, node: jump, secret: "", remove: false, allowKeychain: false)
            try show(nodeEditor, "node")
            try checkGateway(show: show)
            let panel = TerminalPane()
            panel.place(0, 0, 1100, 208)
            var choices = 0
            var launches = 0
            panel.onChooseTarget = { choices += 1 }
            panel.onNew = { launches += 1 }
            panel.chooseTarget.actionBlock?()
            panel.newSession()
            precondition(choices == 1 && launches == 1)
            try show(panel, "terminal-empty")
            defer { panel.stopAll() }
            for _ in 0..<10 { try panel.openFixture(in: FileManager.default.currentDirectoryPath) }
            panel.defaultProfile = saved
            panel.defaultProfile = nil
            precondition(panel.sessions.count == 10 && panel.hasLive)
            for index in [0, 9, 4, 5] {
                let session = panel.sessions[index]
                panel.switchTo(session)
                panel.layoutSubtreeIfNeeded()
                precondition(!session.screen.isHidden && !session.tab.isHidden && !session.close.isHidden)
                precondition(panel.sessions.filter { !$0.screen.isHidden }.count == 1)
            }
            try show(panel, "terminal-many")
            window.setContentSize(NSSize(width: 580, height: 115))
            panel.layoutSubtreeIfNeeded()
            precondition(panel.selected!.tab.frame.width >= 60 && !panel.switcher.isHidden)
            precondition(panel.selected!.close.frame.maxX <= panel.switcher.frame.minX)
            panel.stopAll()
            precondition(panel.sessions.isEmpty && panel.selected == nil && !panel.hasLive)
            print(
                "ServerSettings PASS · migration, login-only switch, node file targets, independent and shared credentials, 10 local PTYs"
            )
        }

        @MainActor
        static func checkScope(_ previous: SSHProfile) throws {
            let ordinary = ServerSettingsPanel(profiles: [previous], editing: 0)
            precondition(ordinary.loginOnly.state == .off && ordinary.connect.text == "保存并连接")
            let unchanged = try ordinary.persist()
            precondition(unchanged == previous && unchanged.loginOnly == nil)
            let fresh = ServerSettingsPanel(profiles: [])
            fresh.fields.host.stringValue = "gateway.invalid"
            func asUser(_ name: String) {
                fresh.fields.user.stringValue = name
                fresh.controlTextDidChange(
                    Notification(name: NSControl.textDidChangeNotification, object: fresh.fields.user))
            }
            precondition(fresh.loginOnly.state == .off && fresh.connect.isEnabled && fresh.save.isEnabled)
            for user in ["worker", "demo", "gateway"] {
                asUser(user)
                precondition(fresh.loginOnly.state == .off && fresh.connect.isEnabled)
            }
            fresh.loginOnly.state = .on
            fresh.loginOnly.sendAction(fresh.loginOnly.action, to: fresh.loginOnly.target)
            asUser("other")
            precondition(fresh.loginOnly.state == .on && !fresh.connect.isEnabled && fresh.save.isEnabled)
            let noNodes = try fresh.persist()
            precondition(noNodes.isLoginOnly && noNodes.sftpNodes.isEmpty)
            let terminal = ServerSettingsPanel(profiles: [noNodes], editing: 0, terminalOnly: true)
            precondition(terminal.connect.isEnabled && terminal.connect.text == "保存并新建终端")
            fresh.loginOnly.state = .off
            fresh.loginOnly.sendAction(fresh.loginOnly.action, to: fresh.loginOnly.target)
            asUser("gateway")
            precondition(fresh.loginOnly.state == .off && fresh.connect.isEnabled)
            fresh.fields.nameBox.stringValue = "Ordinary server"
            let explicit = try fresh.persist()
            precondition(explicit.loginOnly == false && !explicit.isLoginOnly)
            let saved = try JSONDecoder().decode(SSHProfile.self, from: JSONEncoder().encode(explicit))
            let reopen = ServerSettingsPanel(profiles: [saved], editing: 0)
            precondition(reopen.loginOnly.state == .off)
            reopen.loginOnly.state = .on
            reopen.loginOnly.sendAction(reopen.loginOnly.action, to: reopen.loginOnly.target)
            reopen.fields.user.stringValue = "worker"
            reopen.stageNode(SSHNode(name: "gateway", host: saved.host.uppercased(), viaHost: false))
            precondition(!reopen.connect.isEnabled)
            let target = SSHNode(name: "node", host: "node01", nestedSSH: true)
            reopen.stageNode(target)
            precondition(reopen.connect.text == "保存并选节点" && reopen.connect.isEnabled)
            let configured = try reopen.persist()
            precondition(configured.loginOnly == true && configured.sftpNodes == [target])
            var legacy = configured
            legacy.loginOnly = nil
            let migrated = ServerSettingsPanel(profiles: [legacy], editing: 0)
            precondition(migrated.loginOnly.state == .on && migrated.connect.isEnabled)
        }

        @MainActor
        static func checkGateway(show: (NSView, String) throws -> Void) throws {
            let entry = ServerSettingsPanel(profiles: [])
            entry.fields.host.stringValue = "192.0.2.10"
            entry.fields.nameBox.stringValue = "示例集群"
            entry.fields.user.stringValue = "demo"
            entry.fields.password.stringValue = "fixture-gateway"
            entry.loginOnly.state = .on
            entry.loginOnly.sendAction(entry.loginOnly.action, to: entry.loginOnly.target)
            var parent = try entry.fields.profile()
            parent.loginOnly = true
            let editor = ServerNodePanel(
                parent: parent, node: nil, secret: "", remove: false, allowKeychain: true)
            let f = editor.fields
            precondition(editor.route.indexOfSelectedItem == 2 && !editor.share.isHidden)
            precondition(!f.password.isHidden && f.forget.isHidden && f.password.isEnabled)
            precondition(f.identity.isHidden && f.choose.isHidden && !f.commandPreview.isHidden)
            f.host.stringValue = "node01"
            editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: f.host))
            precondition(f.commandPreview.stringValue == "ssh node01")
            let node = try editor.readNode()
            precondition(node.viaGateway && node.viaHost && !node.sharePassword && node.user.isEmpty)
            precondition(node.name == "node01" && node.folder.isEmpty && node.identity.isEmpty)
            f.password.stringValue = "fixture-inner"
            entry.stageNode(node, secret: f.password.stringValue)
            precondition(entry.loginOnly.state == .on && entry.connect.isEnabled)
            precondition(entry.connect.text == "保存并选节点")
            let saved = try entry.persist()
            let target = saved.forNode(node)
            precondition(SSHPasswords.has(saved) && SSHPasswords.has(target))
            precondition(SSHPasswords.account(for: target) != SSHPasswords.account(for: saved))
            precondition(saved.isLoginOnly && !target.isLoginOnly && saved.sftpNodes == [node])
            let data = try JSONEncoder().encode(saved)
            precondition(!String(decoding: data, as: UTF8.self).contains("fixture-"))
            let restored = try JSONDecoder().decode(SSHProfile.self, from: data)
            precondition(restored == saved && restored.nodes[0].viaGateway)
            let reopened = ServerNodePanel(
                parent: restored, node: restored.nodes[0], secret: "", remove: false, allowKeychain: true)
            precondition(reopened.route.indexOfSelectedItem == 2)
            precondition(!reopened.fields.forget.isHidden && reopened.fields.password.stringValue.isEmpty)
            try show(reopened, "node-gateway")
            try show(entry, "servers-gateway")
            reopened.share.state = .on
            reopened.share.sendAction(reopened.share.action, to: reopened.share.target)
            precondition(reopened.fields.forget.isHidden && reopened.fields.password.isHidden)
            let shared = try reopened.readNode()
            precondition(shared.viaGateway && shared.sharePassword)
            precondition(SSHPasswords.account(for: restored.forNode(shared)) == SSHPasswords.account(for: restored))
            let sharedForm = ServerSettingsPanel(profiles: [saved], editing: 0, allowKeychain: false)
            sharedForm.stageNode(shared, secret: "ignored", erase: true)
            let sharedResult = try sharedForm.persist()
            precondition(sharedResult.nodes[0].sharePassword && SSHPasswords.has(target))
            try show(reopened, "node-shared")
            reopened.share.state = .off
            reopened.share.sendAction(reopened.share.action, to: reopened.share.target)
            precondition(!reopened.fields.password.isHidden && !reopened.fields.forget.isHidden)
            let changedGateway = ServerSettingsPanel(profiles: [saved], editing: 0)
            changedGateway.stageNode(node, secret: "only-for-original-route")
            changedGateway.fields.host.stringValue = "another.invalid"
            let other = try changedGateway.fields.profile().forNode(node)
            do {
                _ = try changedGateway.persist()
                fatalError("Staged credential was redirected to another login route")
            } catch {
                precondition(SSHPasswords.has(target) && !SSHPasswords.has(other))
            }
            changedGateway.stageNode(node)
            _ = try changedGateway.persist()
            precondition(!SSHPasswords.has(other))
            let erasing = ServerSettingsPanel(profiles: [saved], editing: 0)
            erasing.stageNode(node, erase: true)
            _ = try erasing.persist()
            precondition(!SSHPasswords.has(target) && SSHPasswords.has(saved))
            let old = SSHNode(name: "跳板", host: "node02", identity: "/tmp/key")
            let account = parent.forNode(old)
            try SSHPasswords.save("fixture-node", for: account)
            let editing = ServerNodePanel(
                parent: parent, node: old, secret: "uncommitted", remove: true, allowKeychain: true)
            precondition(editing.route.indexOfSelectedItem == 0 && !editing.fields.forget.isHidden)
            func select(_ index: Int) {
                editing.route.selectItem(at: index)
                editing.route.sendAction(editing.route.action, to: editing.route.target)
            }
            editing.share.state = .on
            select(2)
            precondition(!editing.share.isHidden && editing.fields.forget.isHidden)
            precondition(editing.fields.forget.state == .off && editing.fields.password.isHidden)
            precondition(editing.fields.password.stringValue.isEmpty)
            editing.share.state = .off
            select(2)
            precondition(!editing.fields.password.isHidden && editing.fields.forget.isHidden)
            let migrated = try editing.readNode()
            precondition(migrated.viaGateway && !migrated.sharePassword && migrated.identity.isEmpty)
            precondition(migrated.id == old.id)
            var original = parent
            original.nodes = [old]
            let settings = ServerSettingsPanel(profiles: [original], editing: 0)
            settings.stageNode(migrated, secret: "migrated-node")
            _ = try settings.persist()
            precondition(
                SSHPasswords.has(account) && SSHPasswords.has(parent) && SSHPasswords.has(parent.forNode(migrated)))
            precondition(SSHPasswords.account(for: account) != SSHPasswords.account(for: parent.forNode(migrated)))
            select(1)
            precondition(!editing.fields.password.isHidden && !editing.fields.identity.isHidden)
            let direct = try editing.readNode()
            precondition(!direct.viaHost && !direct.viaGateway && direct.identity == old.identity)
            select(0)
            let jump = try editing.readNode()
            precondition(jump == old)
        }
    }
#endif
