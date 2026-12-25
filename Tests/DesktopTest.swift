import AppKit
import Darwin

@main struct DesktopTest {
    @MainActor static func main() throws {
        setbuf(stdout, nil)
        alarm(90)
        print("Launching UI")
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let dest = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let tmp = kdFM.temporaryDirectory.appendingPathComponent("RepublicIDE-" + UUID().uuidString, isDirectory: true)
        try kdFM.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? kdFM.removeItem(at: tmp) }
        try verifyIndependentConnections(tmp, preview: dest.appendingPathComponent("files.png"))
        print("Start desk")
        let desk = Desk(testing: true)
        desk.confirmDirectoryChange = { _, _, _ in true }
        print("Desk ready")
        verifyFonts(desk)
        desk.installMenu()
        print("Menu ready")
        func wait(_ name: String, until flag: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(10)
            while !flag() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.04)) }
            if !flag() {
                print(
                    "STATE", desk.left.count, desk.project.count, desk.project.folder, desk.project.openPaths,
                    desk.project.rows.map { $0.node.path }, desk.tabs.buffers.count)
                throw KError("Timeout " + name + " " + desk.bottom.messages.prefix(3).joined(separator: " / "))
            }
            print("PASS", name)
        }
        func bitmapForPreview(_ v: NSView) throws -> NSBitmapImageRep {
            // Use a Retina-sized backing store even on a headless 1x display.
            let scale = 2
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(v.W) * scale, pixelsHigh: Int(v.H) * scale,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { throw KError("Cannot allocate snapshot") }
            rep.size = v.bounds.size
            v.cacheDisplay(in: v.bounds, to: rep)
            return rep
        }
        func save(_ key: String) throws {
            try autoreleasepool {
                let v = desk.root
                desk.arrange()
                v.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.25))
                v.layoutSubtreeIfNeeded()
                let rep = try bitmapForPreview(v)
                try rep.representation(using: .png, properties: [:])!.write(
                    to: dest.appendingPathComponent(key + ".png"))
            }
        }
        func snapshotForm(_ view: NSView, _ name: String) throws {
            let dialog = NSWindow(
                contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            dialog.appearance = NSAppearance(named: .darkAqua)
            dialog.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let bitmap = try bitmapForPreview(view)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: dest.appendingPathComponent(name + ".png"))
            dialog.contentView = nil
        }
        let nodes = [
            SSHNode(name: "计算节点 01", host: "node01", nestedSSH: true),
            SSHNode(name: "计算节点 02", host: "node02", sharePassword: true, nestedSSH: true),
            SSHNode(name: "计算节点 03", host: "node03", nestedSSH: true),
        ]
        let example = SSHProfile(
            name: "示例集群", host: "192.0.2.10", user: "demo", port: 22, identity: "", folder: "~",
            nodes: nodes)
        let form = ServerSettingsPanel(profiles: [example], editing: 0, allowKeychain: false)
        try snapshotForm(form, "settings")
        let nodeForm = ServerNodePanel(
            parent: example, node: nodes[0], secret: "", remove: false, allowKeychain: false)
        let resolved = example.forNode(try nodeForm.readNode())
        precondition(resolved.viaGateway && resolved.terminalLabel == "网关 → node01" && !resolved.isLoginOnly)
        precondition(example.isLoginOnly && example.sftpNodes == nodes)
        let session = ShellSession(resolved, path: nil, id: 1)
        precondition(session.label == resolved.terminalLabel && session.site.viaGateway)
        try snapshotForm(nodeForm, "node")
        try checkFileTargets(desk, example, session, tmp)
        desk.loadExample(tmp.path)
        print("Example scheduled")
        try wait("demo local tree + editor") {
            desk.tabs.current != nil && desk.left.count > 2 && desk.project.count == 10
        }
        if let img = NSImage(contentsOfFile: "Resources/AppIcon.icns") { desk.brand.image = img }
        print("pid", ProcessInfo.processInfo.processIdentifier)
        try save("local")
        precondition(desk.projectMenu.text == "RepublicIDE" && desk.tabs.intro.stringValue == "RepublicIDE")
        precondition(desk.window.title.hasSuffix(" — RepublicIDE"))
        let menuLabels = (app.mainMenu?.items ?? []).flatMap { $0.submenu?.items.map(\.title) ?? [] }
        precondition(menuLabels.contains("关于 RepublicIDE") && menuLabels.contains("RepublicIDE 使用说明"))
        let width = (desk.projectMenu.text as NSString).size(withAttributes: [.font: desk.projectMenu.f]).width
        precondition(desk.projectMenu.W >= ceil(width) + 2 * desk.projectMenu.pad + 18)
        precondition(desk.projectMenu.frame.maxX < desk.toolProject.frame.minX)
        precondition(desk.toolProject.frame.maxX < desk.toolEditor.frame.minX)
        print("PASS RepublicIDE window, menus, welcome and toolbar fit")
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        print("Local sample after rendering")
        reportMemory()
        let toolbarPoint = desk.topServer.convert(NSPoint(x: 12, y: 12), to: desk.root.superview)
        let target = desk.root.hitTest(toolbarPoint)
        print("Toolbar hit target", String(describing: target))
        precondition(target === desk.topServer)
        precondition(desk.topServer.actionBlock != nil)
        precondition(!desk.navShown && !desk.transferShown && !desk.aiShown)
        precondition(desk.terminalShown && desk.bottom.terminal.W == desk.root.W)
        precondition(desk.ai.indexView.frame.maxY < desk.remotePanel.frame.minY)
        precondition(desk.remotePanel.frame.maxY < desk.bottom.terminal.frame.minY)
        precondition(desk.remotePanel.blank.isHidden == false)
        desk.toolProject.fired()
        precondition(desk.navShown && !desk.nav.isHidden && desk.project.store === desk.local)
        desk.topAI.fired()
        precondition(desk.aiShown && !desk.ai.isHidden && desk.tabs.isHidden)
        try save("chat")
        desk.topAI.fired()
        precondition(!desk.aiShown && !desk.tabs.isHidden)
        desk.ai.onExpand?()
        precondition(desk.aiShown)
        desk.toolTransfer.fired()
        precondition(desk.transferShown && desk.ai.isHidden && !desk.bottom.terminal.isHidden)
        desk.root.layoutSubtreeIfNeeded()
        let savedWidth = desk.bottom.left.W
        desk.bottom.divider.move?(43)
        desk.root.layoutSubtreeIfNeeded()
        precondition(abs(desk.bottom.left.W - savedWidth - 43) <= 1)
        let navWidth = desk.nav.W
        desk.sepLeft.move?(25)
        precondition(abs(desk.nav.W - navWidth - 25) <= 1)
        let chatHeight = desk.ai.indexView.H
        desk.sepChat.move?(17)
        precondition(abs(desk.ai.indexView.H - chatHeight - 17) <= 1)
        let sideWidth = desk.remotePanel.W
        desk.sepAI.move?(-12)
        precondition(desk.remotePanel.W == sideWidth + 12)
        let shellHeight = desk.bottom.terminal.H
        desk.sepBottom.move?(-16)
        precondition(desk.bottom.terminal.H == shellHeight + 16)
        desk.root.layoutSubtreeIfNeeded()
        for divider in [desk.sepBottom, desk.sepLeft, desk.sepChat, desk.sepAI, desk.bottom.divider] {
            let point = divider.convert(NSPoint(x: divider.W / 2, y: divider.H / 2), to: desk.root.superview)
            precondition(desk.root.hitTest(point) === divider, "splitter must receive mouse events")
        }
        try verifyFreeLayout(desk)
        desk.bottom.ratio = 0.5
        desk.bottom.needsLayout = true
        desk.navWidth = 225
        desk.rightWidth = 302
        desk.bottomHeight = 238
        desk.chatProportion = 0.43
        desk.toolTransfer.fired()
        precondition(desk.surface == .editor && !desk.tabs.isHidden)
        desk.toolSidebar.fired()
        precondition(desk.remotePanel.isHidden && desk.ai.indexView.isHidden)
        desk.toolSidebar.fired()
        desk.toolTerminal.fired()
        precondition(!desk.terminalShown && desk.bottom.terminal.isHidden)
        desk.toolTerminal.fired()
        precondition(desk.terminalShown && !desk.bottom.terminal.isHidden)
        print("PASS toolbar, initial state, presentation, five draggable splitters and independent terminal")
        try save("offline")
        let panel = desk.bottom.terminal
        try panel.openFixture(in: desk.left.folder)
        guard let shell = panel.selected else { throw KError("missing session") }
        try wait("terminal prompt") { shell.screen.plainText.contains("test $") }
        shell.screen.insertText("ls -1 scripts")
        shell.screen.insertText("\r")
        try wait("PTY to renderer") { shell.screen.plainText.contains("summary.py") }
        shell.screen.insertText("head -n 3 data/requests.csv")
        shell.screen.insertText("\r")
        try wait("interactive output") {
            shell.screen.plainText.contains("API,1,5.8")
                && shell.screen.plainText.components(separatedBy: "test $").count >= 4
        }
        try save("terminal")
        shell.screen.insertText("printf '文件数  '; ls -1 | wc -l")
        shell.screen.insertText("\r")
        try wait("interactive pipelines and UTF-8") {
            shell.screen.plainText.contains("文件数  ")
                && shell.screen.plainText.components(separatedBy: "test $").count >= 5
        }
        desk.toolTransfer.fired()
        precondition(desk.transferShown && desk.bottom.mode == 0 && shell.pty.isRunning)
        desk.toolTerminal.fired()
        precondition(shell.pty.isRunning)
        desk.toolTerminal.fired()
        desk.toolEditor.fired()
        precondition(panel.sessions.count == 1 && shell.pty.isRunning)
        try panel.openFixture()
        precondition(panel.sessions.count == 2)
        let second = panel.selected!
        try wait("second PTY") { second.screen.plainText.contains("test $") }
        second.screen.insertText("printf '%s%s' workspace -two; exit\r")
        try wait("second PTY exit") { second.ended }
        precondition(second.screen.plainText.contains("workspace-two"))
        precondition(!shell.screen.plainText.contains("workspace-two"))
        panel.close(second)
        precondition(panel.selected === shell)
        print("PASS terminal pane, independent sessions and live tab switching")
        // Like htop on a many-core machine, this process fills the first
        // ten rows with counters. Process rows are visible only after WINCH.
        let monitor = tmp.appendingPathComponent("monitor.sh")
        try #"""
        set -eu
        draw() {
            set -- $(stty size)
            printf '\033[H\033[2J\033[1;36mPTY resize test    %s x %s\033[0m' "$2" "$1"
            i=2
            while [ "$i" -lt 10 ] && [ "$i" -lt "$1" ]; do
                printf '\033[%s;1HCPU group %s' "$i" "$i"
                i=$((i+1))
            done
            if [ "$1" -gt 14 ]; then
                printf '\033[11;1H\033[30;42m PID   USER     CPU%%     MEM%%   COMMAND                 \033[0m'
                printf '\033[12;1H 201   demo     25.0      1.2   fixture-worker'
            fi
            printf '\033[%s;1Hfooter-row-%s' "$1" "$1"
        }
        printf '\033[?1049h'
        trap 'draw' WINCH
        draw
        while :; do
            if read -r end; then break; fi
        done
        printf '\033[?1049l'
        """#.write(to: monitor, atomically: true, encoding: .utf8)
        try panel.openFixture(in: tmp.path)
        let live = panel.selected!
        try wait("monitor shell") { live.screen.plainText.contains("test $") }
        let originalRows = live.screen.rows
        live.screen.insertText("exec /bin/sh monitor.sh\r")
        try wait("monitor initial tty size") { live.screen.plainText.contains("footer-row-\(originalRows)") }
        precondition(!live.screen.plainText.contains("fixture-worker"))
        desk.sepBottom.move?(-210)
        desk.root.layoutSubtreeIfNeeded()
        try wait("dragging terminal updates full-screen process list") {
            live.screen.rows > 14 && live.screen.plainText.contains("fixture-worker")
                && live.screen.plainText.contains("footer-row-\(live.screen.rows)")
        }
        let enlargedRows = live.screen.rows
        panel.maximize.fired()
        try wait("maximize propagates full-screen size") {
            live.screen.rows > enlargedRows && live.screen.plainText.contains("footer-row-\(live.screen.rows)")
        }
        panel.maximize.fired()
        try wait("restore propagates full-screen size") {
            live.screen.rows == enlargedRows && live.screen.plainText.contains("footer-row-\(live.screen.rows)")
        }
        live.screen.insertText("done\r")
        try wait("monitor exit") { live.ended }
        panel.close(live)
        desk.sepBottom.resetSize?()
        desk.root.layoutSubtreeIfNeeded()
        desk.bottom.select(0)
        desk.bottom.queue.storageRoot = tmp.appendingPathComponent("jobs")
        let site = SSHProfile(
            name: "offline sftp", host: "fixture.test", user: "demo", port: 2222, identity: "", folder: "~")
        let remoteRoot = tmp.appendingPathComponent("cluster")
        try kdFM.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        let client = SFTPClient(testRoot: remoteRoot)
        let server = Store(client, title: "本机测试 SFTP")
        desk.start(server, profile: site)
        try wait("connect + browse") {
            desk.right.store === server && desk.remoteTree.store === server && desk.project.store === desk.local
        }
        precondition(!desk.transferShown && shell.pty.isRunning)
        // A refused, failed or cancelled switch must not close a usable file site.
        desk.connect(example)
        precondition(desk.connecting == nil && desk.remote === server && desk.activeProfile == site)
        desk.start(Store(title: "无法连接的模拟节点"), profile: resolved)
        try wait("failed node connection preserves the open SFTP site") { desk.connecting == nil }
        precondition(desk.activeProfile == site && desk.remote === server && client.isConnected)
        desk.start(Store(title: "已取消的模拟节点"), profile: resolved)
        precondition(desk.connecting != nil)
        desk.serverMenu()
        precondition(desk.connecting == nil && desk.activeProfile == site && desk.right.store === server)
        desk.toolTransfer.fired()
        let localSearch = desk.bottom.left.locator
        let remoteSearch = desk.bottom.right.locator
        localSearch.field.stringValue = "SCRIPT"
        localSearch.edited()
        precondition(desk.left.count == 1 && desk.left.rows.first?.node.name == "scripts")
        localSearch.locate()
        try wait("enter matching local directory") {
            desk.left.folder.hasSuffix("/scripts") && desk.left.count == 3
        }
        precondition(localSearch.field.stringValue == "")
        localSearch.field.stringValue = "../data/requests.csv"
        localSearch.locate()
        try wait("locate named file by relative path") { desk.left.selected.first?.name == "requests.csv" }
        localSearch.field.stringValue = desk.project.folder
        localSearch.locate()
        try wait("absolute path jump") { desk.left.folder == desk.project.folder }
        let scripts = desk.left.rows.first { $0.node.name == "scripts" }!.node
        desk.send(desk.left, [scripts])
        try wait("recursive upload") { desk.bottom.queue.jobs.last?.state == .done && desk.right.count > 0 }
        let source = desk.right.folder + "/scripts/summary.py"
        remoteSearch.field.stringValue = "scripts"
        remoteSearch.edited()
        precondition(desk.right.count == 1 && desk.left.count > 2)
        remoteSearch.locate()
        try wait("remote filter then enter") { desk.right.folder.hasSuffix("/scripts") && desk.right.count == 3 }
        remoteSearch.field.stringValue = "py"
        remoteSearch.edited()
        precondition(desk.right.rows.first?.node.name == "summary.py" && desk.right.count == 1)
        remoteSearch.clear()
        remoteSearch.field.stringValue = source
        remoteSearch.locate()
        try wait("locate remote file by path") { desk.right.selected.first?.name == "summary.py" }
        desk.right.activate()
        precondition(desk.surface == .editor)
        desk.right.parent()
        try wait("return remote parent") { desk.right.folder == desk.remoteTree.folder }
        try wait("open remote text") { desk.tabs.current?.store === server }
        let remoteTab = desk.tabs.current!
        let text = "# 测试\n"
        remoteTab.editor.selectedRange = NSRange(location: 0, length: 0)
        remoteTab.editor.insertSnippet(text)
        precondition(remoteTab.dirty)
        desk.showChat()
        desk.showTransfer()
        desk.showEditor()
        precondition(desk.tabs.current === remoteTab && remoteTab.dirty && shell.pty.isRunning)
        desk.tabs.save()
        try wait("remote edit and atomic save") { !remoteTab.dirty && !remoteTab.saving }
        let str = try String(contentsOfFile: source, encoding: .utf8)
        precondition(str.hasPrefix(text))
        desk.remoteTree.openPaths.insert(parentOf(source))
        desk.remoteTree.flatten()
        try wait("expand remote folder") { desk.remoteTree.count >= 4 }
        try save("remote")
        func descend(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap { descend($0) } }
        func clickIndex(_ hint: String) {
            let rows = descend(desk.ai.indexView).compactMap { $0 as? NSButton }
            guard let row = rows.first(where: { $0.toolTip?.contains(hint) == true }) else {
                fatalError("chat missing")
            }
            let point = row.convert(.init(x: 12, y: 11), to: desk.root.superview)
            precondition(desk.root.hitTest(point) === row, "Chat row must be clickable")
            row.performClick(nil)
        }
        let defaults = UserDefaults.standard
        let key = "KiteDesk.AI.selected.v1"
        let prior = defaults.object(forKey: key)
        defer { defaults.set(prior, forKey: key) }
        clickIndex("新对话 1")
        precondition(desk.aiShown && desk.ai.W > desk.ai.indexView.W && shell.pty.isRunning)
        let draft = descend(desk.ai).compactMap { $0 as? NSTextView }.first!
        draft.string = "如何按服务统计平均响应时间？"
        draft.didChangeText()
        desk.showEditor()
        desk.root.layoutSubtreeIfNeeded()
        clickIndex("新建 Claude 对话")
        precondition(desk.aiShown && draft.string.isEmpty)
        draft.string = "检查当前脚本中的异常处理。"
        draft.didChangeText()
        desk.root.layoutSubtreeIfNeeded()
        clickIndex("新对话 1")
        precondition(draft.string == "如何按服务统计平均响应时间？")
        print("PASS integrated AI index, one-click expansion, isolated draft and terminal continuity")
        try panel.openFixture(in: desk.project.folder)
        let auxiliary = panel.selected!
        try wait("second live shell") { auxiliary.screen.plainText.contains("test $") }
        panel.switchTo(shell)
        try save("conversation")
        desk.showEditor()
        try save("workspace")
        precondition(desk.remoteTree.openFile == source)
        precondition(desk.project.openFile == nil)
        precondition(remoteTab.tab.text.contains("远程"))
        precondition(desk.tabs.buffers.first?.tab.text.contains("本地") == true)
        let nodeButton = desk.bottom.terminal.chooseTarget
        let labelWidth = (nodeButton.text as NSString).size(withAttributes: [.font: nodeButton.f]).width
        precondition(nodeButton.W - 18 - nodeButton.pad * 2 - 6 - nodeButton.iconSize > labelWidth)
        precondition(desk.type.intrinsicContentSize.width <= desk.type.W)
        print("PASS active file highlight, duplicate tab labels and unabridged node and language text")
        auxiliary.screen.insertText("exit\r")
        try wait("auxiliary session exit") { auxiliary.ended }
        panel.close(auxiliary)
        desk.toolProject.fired()
        desk.showTransfer()
        desk.left.navigate(mergePath(desk.project.folder, "scripts"))
        desk.right.navigate(parentOf(source))
        try wait("independent dual listings") { desk.right.count == 3 && desk.left.count == 3 }
        try save("transfer")
        desk.toolProject.fired()
        try fileActions(desk, local: true) { try save("local-edit") }
        desk.toolProject.fired()
        try fileActions(desk, local: false) { try save("remote-edit") }
        try dragFiles(desk)
        desk.right.parent()
        try wait("return to remote root") { desk.right.folder == desk.remoteTree.folder }
        let scratch = tmp.appendingPathComponent("download")
        try kdFM.createDirectory(at: scratch, withIntermediateDirectories: true)
        desk.left.navigate(scratch.path)
        try wait("change local directory") { desk.left.folder.hasSuffix("/download") }
        desk.send(desk.right, [desk.right.rows[0].node])
        try wait("recursive download") { desk.bottom.queue.jobs.last?.state == .done && desk.left.count > 0 }
        let downloaded = try String(
            contentsOf: scratch.appendingPathComponent("scripts/summary.py"), encoding: .utf8)
        precondition(downloaded == str)
        desk.bottom.select(1)
        try save("queue")
        print("After transfers")
        reportMemory()
        let dst = desk.left.folder
        desk.bottom.queue.conflict = { _ in 1 }
        desk.send(desk.right, [desk.right.rows[0].node])
        try wait("same-name skip") { desk.bottom.queue.jobs.last?.state == .skipped }
        let intact = try String(contentsOfFile: dst + "/scripts/summary.py", encoding: .utf8)
        precondition(intact == str)
        desk.bottom.queue.conflict = { _ in 3 }
        desk.send(desk.right, [desk.right.rows[0].node])
        try wait("same-name cancel") { desk.bottom.queue.jobs.last?.state == .stopped }
        desk.bottom.queue.conflict = { _ in 2 }
        desk.send(desk.right, [desk.right.rows[0].node])
        try wait("same-name overwrite") { desk.bottom.queue.jobs.last?.state == .done }
        precondition(desk.bottom.queue.jobs.count == 4)
        let payload = Data((0..<(2_097_152 + 109)).map { UInt8(truncatingIfNeeded: ($0 >> 7) ^ $0) })
        let folder = scratch.appendingPathComponent("batch")
        try kdFM.createDirectory(at: folder, withIntermediateDirectories: true)
        let small = folder.appendingPathComponent("01.tsv")
        let big = folder.appendingPathComponent("02.bin")
        try Data("sample".utf8).write(to: small)
        try payload.write(to: big)
        let queue = desk.bottom.queue
        queue.prune()
        func pauseOnProgress() {
            queue.testProgress = { id, sent, total in
                if total > 1_000_000 && sent >= 524288 {
                    DispatchQueue.main.sync {
                        guard let job = queue.jobs.first(where: { $0.id == id }) else { return }
                        precondition(desk.bottom.grid.job === job)
                        precondition(desk.bottom.pause.isEnabled)
                        desk.bottom.pause.fired()
                    }
                }
            }
        }
        pauseOnProgress()
        desk.bottom.select(1)
        let sourceNode = Node(folder.path, true)
        queue.add([sourceNode], upload: true, dir: desk.right.folder, store: server)
        try wait("pause nested upload button") { queue.jobs.first?.state == .paused }
        let id = queue.jobs.first!.id
        precondition(queue.jobs.first!.percent > 0 && queue.jobs.first!.percent < 1)
        try save("paused")
        let recorded = try TransferJournal(at: queue.storageRoot!, profile: site).restore()
        precondition(recorded.count == 1)
        var other = site
        other.user = "other"
        let isolated = try TransferJournal(at: queue.storageRoot!, profile: other).restore()
        precondition(isolated.isEmpty)
        // Simulate a fresh launch by destroying all in-memory queue state and reconnecting.
        precondition(desk.disconnect())
        precondition(desk.fileClipboard == nil && desk.right.cutPaths.isEmpty)
        precondition(desk.remoteTree.store == nil && desk.project.store === desk.local && shell.pty.isRunning)
        shell.screen.insertText("exit\r")
        try wait("PTY close") { shell.ended }
        panel.close(shell)
        precondition(!panel.hasLive && panel.sessions.isEmpty)
        precondition(queue.jobs.isEmpty)
        let secondClient = SFTPClient(testRoot: remoteRoot)
        let secondStore = Store(secondClient, title: "本机测试 SFTP")
        desk.start(secondStore, profile: site)
        try wait("restore only after reconnect") {
            desk.right.store === secondStore && queue.jobs.first?.state == .paused
        }
        precondition(queue.jobs.first?.id == id && desk.bottom.mode == 1)
        queue.testProgress = nil
        var repeated = 0
        queue.conflict = { _ in
            repeated += 1
            return 1
        }
        desk.bottom.resume.fired()
        try wait("resume after reconnect") { queue.jobs.first?.state == .done }
        precondition(
            repeated == 0 && queue.jobs.first?.resumedBytes == 524288 && queue.jobs.first?.reusedFiles == 1)
        let completed = try Data(contentsOf: remoteRoot.appendingPathComponent("batch/02.bin"))
        precondition(completed == payload)
        let downloadedFile = scratch.appendingPathComponent("02.bin")
        queue.prune()
        pauseOnProgress()
        let sourceFile = Node(desk.right.folder + "/batch/02.bin", false, size: Int64(payload.count))
        queue.add([sourceFile], upload: false, dir: scratch.path, store: secondStore)
        try wait("pause download button") { queue.jobs.first?.state == .paused }
        queue.testProgress = nil
        desk.bottom.resume.fired()
        try wait("resume download button") { queue.jobs.first?.state == .done }
        let match = try Data(contentsOf: downloadedFile)
        precondition(match == payload && queue.jobs.first?.resumedBytes == 524288)
        try save("continued")
        queue.prune()
        try kdFM.removeItem(at: downloadedFile)
        pauseOnProgress()
        queue.add([sourceFile], upload: false, dir: scratch.path, store: secondStore)
        try wait("pause before discard") { queue.jobs.first?.state == .paused }
        queue.discard(queue.jobs.first!)
        try wait("discard partial") { queue.jobs.first?.state == .stopped }
        let files = try kdFM.contentsOfDirectory(atPath: scratch.path)
        precondition(!files.contains(where: { $0.hasSuffix(".part") }))
        let rest = try TransferJournal(at: queue.storageRoot!, profile: site).restore()
        precondition(rest.isEmpty)
        queue.testProgress = nil
        print("PASS queue controls, saved UUID, folder receipts, account isolation, byte equality and cleanup")
        desk.window.setContentSize(.init(width: 960, height: 630))
        desk.showTransfer()
        desk.toolProject.fired()
        try save("compact")
        precondition(desk.bottom.left.W > 0 && desk.bottom.right.W > 0)
        precondition(desk.bottom.left.W + desk.bottom.right.W + 1 == desk.bottom.W)
        desk.showChat()
        try save("compact-chat")
        desk.disconnect()
        desk.finish()
        print("Desktop test passed")
    }

    @MainActor
    static func checkFileTargets(_ desk: Desk, _ cluster: SSHProfile, _ session: ShellSession, _ tmp: URL) throws {
        var mixed = cluster
        mixed.nodes += [
            SSHNode(name: "登录别名", host: cluster.user + "@" + cluster.host, nestedSSH: true),
            SSHNode(name: "登录地址", host: cluster.host, viaHost: false),
            SSHNode(name: "直连节点", host: "node04", viaHost: false),
            SSHNode(name: "跳转节点", host: "node05"),
        ]
        let titles = desk.fileConnectionMenu(only: mixed).items.compactMap { ($0 as? MenuCommand)?.title }
        precondition(titles.count == 5)
        for host in ["node01", "node02", "node03", "node04", "node05"] {
            precondition(titles.contains { $0.hasPrefix(host + " ") })
        }
        var empty = cluster
        empty.nodes = []
        empty.loginOnly = true
        precondition(desk.fileConnectionMenu(only: empty).items.last?.title == "添加计算节点…")
        empty.loginOnly = false
        precondition(desk.fileConnectionMenu(only: empty).items.first?.title.hasPrefix(cluster.host) == true)
        let panel = desk.bottom.terminal
        desk.profiles = [cluster]
        panel.selected = session
        precondition(desk.fileConnectionMenu().items.first?.title.contains("连接当前终端的节点") == true)
        panel.selected = ShellSession(cluster, path: nil, id: 2)
        precondition(!desk.fileConnectionMenu().items.contains { $0.title.contains("连接当前终端的节点") })
        panel.selected = nil
        desk.profiles = []

        let root = tmp.appendingPathComponent("route-journals")
        let target = TransferJournal(at: root, profile: session.site)
        let task = TransferRecord(
            id: UUID(), upload: true, item: Node("/tmp/file"), dest: "/work/file", created: Date())
        try target.create(task)
        var other = cluster
        other.host = "192.0.2.11"
        var jump = cluster.nodes[0]
        jump.nestedSSH = nil
        for profile in [cluster.forNode(cluster.nodes[1]), other.forNode(cluster.nodes[0]), cluster.forNode(jump)] {
            let otherTasks = try TransferJournal(at: root, profile: profile).restore()
            precondition(otherTasks.isEmpty)
        }
        let same = try TransferJournal(at: root, profile: cluster.forNode(cluster.nodes[0])).restore()
        precondition(same.count == 1 && same[0].id == task.id)
        try target.delete(task.id)
        print(
            "PASS node-only file menu, terminal shortcut and transfer isolation across nodes, Gateway hosts and routes")
    }
}
func reportMemory() {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    if status == KERN_SUCCESS { print("footprint", info.phys_footprint, "RSS", info.resident_size) }
}
