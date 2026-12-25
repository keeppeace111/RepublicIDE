import AppKit
import Darwin

/// UI regression with synthetic data and a local OpenSSH subsystem, no network.
@main struct LargeEditorTest {
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KError("FAILED " + message) }
        print("PASS", message)
    }
    @MainActor static func main() throws {
        alarm(140)
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        DeskTheme.dark.apply(to: NSApp, saveTo: nil)
        let root = kdFM.temporaryDirectory.appendingPathComponent("KitePages-" + UUID().uuidString)
        let local = root.appendingPathComponent("Local")
        let remote = root.appendingPathComponent("Results")
        defer { try? kdFM.removeItem(at: root) }
        for d in [local, remote] { try kdFM.createDirectory(at: d, withIntermediateDirectories: true) }
        let header =
            "\u{feff}header\tWebServer\tScheduler\tWorkerPool\tTaskQueue\tReport Service\tGateway\tRouter\tCache\tStorage\r\n"
        var records = ""
        for i in 1...9500 {
            let field = String(format: "LogEntry%06d", i) + "|log_id=LOG-zone01"
            let start = i * 3167 + 99217
            let numbers = (0..<9).map { n in String(100000 + (start + n * 17773) % 510012) }
            records += ([field] + numbers).joined(separator: "\t") + "\r\n"
        }
        let matrix = remote.appendingPathComponent("service_log.tsv")
        let largeChunk = Data(records.utf8)
        try Data(header.utf8).write(to: matrix)
        let writer = try FileHandle(forWritingTo: matrix)
        try writer.seekToEnd()
        let repeats =
            ProcessInfo.processInfo.environment["KITE_HUGE_TEST"] == "1"
            ? 2600 : (CommandLine.arguments.count > 1 ? 320 : 5)
        for _ in 0..<repeats { try writer.write(contentsOf: largeChunk) }
        try writer.close()
        let changes = remote.appendingPathComponent("records.tsv")
        let raw = Data((header + String(repeating: records, count: 3)).utf8)
        try raw.write(to: changes)
        let giantLine = local.appendingPathComponent("long.txt")
        try Data(String(repeating: "字符📄", count: 230000).utf8).write(to: giantLine)
        let text = local.appendingPathComponent("notes.txt")
        let line = "item\tcount\r\n"
        try Data(line.utf8).write(to: text)
        let desk = Desk(size: NSSize(width: 1320, height: 774), testing: true)
        defer { desk.finish() }
        desk.installMenu()
        desk.terminalShown = false
        desk.rightWidth = 283
        desk.chatProportion = 0.32
        desk.openFolder(local.path, reveal: false)
        desk.navShown = false
        if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") { desk.brand.image = icon }
        let seed = SSHProfile(
            name: "Gateway", host: "192.0.2.1", user: "demo", port: 22, identity: "", folder: "~",
            nodes: [SSHNode(name: "node02", host: "node02", nestedSSH: true)])
        desk.makeFileStore = { _ in
            let connection = SFTPClient(testRoot: remote)
            connection.enableIndexTest(script:URL(fileURLWithPath:"Resources/kite_index.py"),
                                       cache:local.appendingPathComponent(".index"))
            return Store(connection, title:"node02")
        }
        desk.connect(seed.forNode(seed.nodes[0]))
        func flush() {
            desk.root.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            desk.root.layoutSubtreeIfNeeded()
        }
        func wait(_ message: String, _ test: () -> Bool) throws {
            let end = Date().addingTimeInterval(18)
            while !test() && Date() < end { flush() }
            try check(test(), message)
            flush()
        }
        try wait("SFTP listing") { desk.remoteTree.rows.contains { $0.node.name == "service_log.tsv" } }
        func open(_ browser: Browser, _ name: String) throws -> Buffer {
            guard let i = browser.rows.firstIndex(where: { $0.node.name == name }) else {
                throw KError("missing " + name)
            }
            browser.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            guard let a = browser.table.doubleAction, browser.table.sendAction(a, to: browser.table.target) else {
                throw KError("missing double click")
            }
            try wait("double-click " + name) { desk.tabs.current?.title == name }
            return desk.tabs.current!
        }
        let file = try open(desk.remoteTree, "service_log.tsv")
        guard let view = file.pager, let pane = file.dataPane else { throw KError("not paged") }
        let grid = pane.grid
        try check(
            view.file.fetched < 1_100_000 && grid.base == 1 && grid.rows > 100 && grid.columns == 10,
            "bounded initial read and header")
        try check(grid.displayLine(0) == 2, "first data row follows header")
        view.input.stringValue = "20234"
        try check(view.input.sendAction(view.input.action!, to: view.input.target), "line input event")
        try wait("jump to line 20234") { !file.saving && grid.selectedLine == 20234 }
        try check(
            grid.base == 0 && grid.inheritedTitles?[1] == "WebServer"
                && grid.rows == grid.sheet?.rows, "full data window with inherited titles")
        try check(view.file.indexStatus=="服务器索引已保存", "built on node")
        view.query.stringValue = "LogEntry008765"
        for (backward, target) in [(false, 27766), (false, 37266), (true, 27766)] {
            view.findNext(backward)
            try wait("full search to \(target)") { !file.saving && grid.selectedLine == target }
        }
        try check(view.file.indexStatus=="服务器索引已复用", "persistent server index in editor")
        pane.showText()
        try check(file.editor.selectedLine == 27766, "retains row in text mode")
        pane.showData()
        try check(grid.selectedLine == 27766, "retains row in data mode")
        let old = view.page.index
        grid.scroll.moveVertically(1e6)
        let anchor = view.visibleLine
        try wait("scroll forward") { !file.saving && view.page.index > old }
        try check(view.visibleLine >= anchor && view.visibleLine < anchor + 100, "preserved forward viewport")
        grid.scroll.moveVertically(-1e6)
        let reverse = view.visibleLine
        try wait("scroll back") { !file.saving && view.page.index == old }
        try check(view.visibleLine <= reverse && view.visibleLine > reverse - 100, "preserved reverse viewport")
        view.jump(27766)
        try wait("return to edited row") { !file.saving && grid.selectedLine == 27766 }
        try check(
            !grid.allowColumnMoves && !pane.apply(.moveColumn(0, 1)) && !file.dirty,
            "partial column reorder prevented")
        grid.select(grid.row, 2)
        try check(pane.apply(.edit(grid.row, 2, "965111")), "edit data cell")
        desk.notice?.cancel()
        desk.notice = nil
        desk.crumb.textColor = Ink.dim
        desk.syncEditor()
        desk.arrange()
        flush()
        if CommandLine.arguments.count > 1 {
            let v = desk.root
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        try check(
            file.dirty && !desk.tabs.editAlert.isHidden && desk.tabs.stepBack.isEnabled, "top notice and undo")
        desk.tabs.stepBack.performClick(nil)
        flush()
        try check(!file.dirty, "undo restores original data")
        if repeats <= 5 {
            view.seek(1)
            try wait("global thumb seeks end") { !file.saving && view.page.end == view.file.size }
        }
        let paged = try open(desk.remoteTree, "records.tsv")
        let nav = paged.pager!
        let sheet = paged.dataPane!
        try check(sheet.apply(.edit(0, 1, "首行001")), "first page edit")
        let start = nav.page.start
        let end = nav.page.end
        let firstEdited = paged.editor.text
        nav.jump(20000)
        try wait("next after grid edit") { !paged.saving && nav.page.targetLine == 20000 && paged.dirty }
        try check(paged.editor.sharedHistory.canUndo, "single undo survives navigation")
        desk.tabs.stepBack.performClick(nil)
        try wait("undo across windows") { !paged.saving && !paged.dirty && nav.page.index == 0 }
        try check(sheet.apply(.edit(0, 1, "首行001")), "reapply first edit")
        nav.jump(20000)
        try wait("return after cross-window undo") { !paged.saving && nav.page.targetLine == 20000 && paged.dirty }
        let second = nav.page
        sheet.showText()
        paged.editor.selectedRange = NSRange(location: 0, length: 0)
        paged.editor.insertSnippet("第二行-")
        let secondEdited = paged.editor.text
        nav.jump(1)
        try wait("first page edit survives") {
            !paged.saving && nav.page.index == 0 && paged.editor.text == firstEdited
        }
        paged.editor.scroll.moveVertically(1e6)
        try wait("raw text scroll") { !paged.saving && nav.page.index > 0 }
        nav.query.stringValue = "第二行-"
        nav.findNext(false)
        try wait("search across staged text edits") { !paged.saving && paged.editor.selectedText == "第二行-" }
        try check(
            try Data(contentsOf: changes) == raw && !desk.disconnect(),
            "dirty disconnect guard, still untouched on server")
        let copy = local.appendingPathComponent("copy.tsv")
        var expected = raw
        expected.replaceSubrange(Int(second.start)..<Int(second.end), with: Data(secondEdited.utf8))
        expected.replaceSubrange(Int(start)..<Int(end), with: Data(firstEdited.utf8))
        desk.tabs.processPage(paged, action: .copy(copy))
        try wait("export complete document") { !paged.saving }
        try check(
            try Data(contentsOf: copy) == expected && paged.dirty, "copy includes all pages, BOM, CRLF and UTF-8")
        desk.tabs.save()
        nav.cancel.actionBlock?()
        try wait("cancel save") { !paged.saving }
        try check(try Data(contentsOf: changes) == raw && paged.dirty, "cancel retained changes and original")
        desk.tabs.save()
        try wait("save all pending pages") { !paged.saving && !paged.dirty }
        try check(try Data(contentsOf: changes) == expected, "byte-accurate SFTP save")
        nav.jump(1)
        try wait("return to first row for in-place edit") { !paged.saving && nav.page.index == 0 }
        sheet.showData()
        let previousStatus = desk.tabs.status
        var savedMessage = ""
        desk.tabs.status = { savedMessage = $0 }
        try check(sheet.apply(.edit(0, 1, "首行002")), "single digit grid edit")
        desk.tabs.save()
        try wait("in-place grid save") { !paged.saving && !paged.dirty }
        desk.tabs.status = previousStatus
        try check(nav.file.savedDelta?.inplace == true && savedMessage.contains("原位写入 1 字节"),
                  "in-place write size visible after save")
        let fragment = try open(desk.left, "long.txt")
        let fragmentNav = fragment.pager!
        try check(fragmentNav.page.fragment && fragment.dataPane?.dataMode == false, "long line uses raw fragments")
        fragmentNav.seek(1)
        try wait("long Unicode final page") { !fragment.saving && fragmentNav.page.index == fragmentNav.count - 1 }
        try check(fragment.editor.text.hasSuffix("字符📄"), "UTF-8 aligned end")
        fragment.editor.selectedRange = NSRange(location: fragment.editor.text.utf16.count, length: 0)
        fragment.editor.insertSnippet("end")
        desk.tabs.save()
        try wait("local paged save") { !fragment.saving && !fragment.dirty }
        try check(try Data(contentsOf: giantLine).suffix(3) == Data("end".utf8), "local paged edit saved")
        let small = try open(desk.left, "notes.txt")
        let grown = String(repeating: line, count: 180000)
        for suffix in ["A", "B"] {
            small.editor.text = grown + suffix
            small.dirty = true
            desk.tabs.save()
            try wait("inline file can grow above threshold and save again") { !small.saving && !small.dirty }
            try check(try Data(contentsOf: text).last == suffix.utf8.first, "growth persisted")
        }
    }
}
