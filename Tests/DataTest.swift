import AppKit
import Darwin

@main struct DataTest {
    static func check(_ condition: @autoclosure () throws -> Bool, _ text: String) throws {
        guard try condition() else { throw KError("FAILED " + text) }
        print("PASS", text)
    }
    static func model() throws {
        let raw = "id,text,n,empty\r\n001,\"列表,项\",1.00,\r\n002,\"a\r\nb\"\"c\",004,\r\n"
        let csv = try DataSheet(raw, extension: "txt")
        try check(
            csv.separator == .comma && csv.rows == 3 && csv.columns == 4 && csv.headerLikely,
            "quoted CSV, CRLF, trailing fields")
        try check(
            csv.value(2, 1) == "a\r\nb\"c" && csv.value(1, 2) == "1.00",
            "escaped quotes, multiline and uncoerced numeric strings")
        try check(
            try csv.setting("列,表", at: 1, 1) == raw.replacingOccurrences(of: "列表,项", with: "列,表"),
            "cell edit preserves untouched source bytes")
        try check(try csv.setting("列表,项", at: 1, 1) == raw, "no-op is byte exact")
        let space = try DataSheet("  env  start    end\n  QA   0420     800  \n", extension: "txt")
        try check(
            space.separator == .space && space.columns == 3 && space.value(1, 1) == "0420",
            "whitespace detection and repeated spaces")
        try check(
            try space.setting("name A", at: 1, 0).contains("  \"name A\"   0420     800  \n"),
            "space-delimited quoting")
        for (sep, text) in [
            (DataSeparator.tab, "name\tcount\nA\t3"), (.pipe, "name|count\nA|3"), (.semicolon, "name;count\nA;3"),
        ] {
            try check(try DataSheet(text, extension: "txt").separator == sep, "automatic " + sep.rawValue)
        }
        let ids = (1...10).map { "entry\($0)|env=QA|start=10  10  20" }.joined(separator: "\n")
        let entries = try DataSheet(ids, extension: "txt")
        try check(entries.columns == 3 && entries.value(0,0) == "entry1|env=QA|start=10", "pipe metadata stays inside a record identifier")
        let ragged = try DataSheet("a,b,c\n1,2\n3,4,5\n6", extension: "csv")
        try check(try ragged.movingColumn(0, to: 2) == "b,c,a\n2,,1\n4,5,3\n,,6", "column move with ragged records")
        try check(
            try ragged.movingColumn(2, to: 0) == "c,a,b\n,1,2\n5,3,4\n,6",
            "move missing field without dropping values")
        try check(
            ragged.movingRow(3, to: 1) == "a,b,c\n6\n1,2\n3,4,5",
            "move bottom row up without changing final newline")
        try check(ragged.movingRow(1, to: 3) == "a,b,c\n3,4,5\n6\n1,2", "move row down")
        try check(
            try DataSheet(ragged.adding(at: 4), extension: "csv").deleting(4) == ragged.original,
            "append and remove without final newline")
        try check(
            try DataSheet(csv.adding(at: 1), extension: "csv").deleting(1) == raw,
            "insert and remove preserve mixed source")
        let empty = try DataSheet("", extension: "tsv")
        try check(try DataSheet(empty.adding(at: 0), extension: "tsv").rows == 1, "insert into empty file")
    }

    @MainActor static func main() throws {
        alarm(100)
        setbuf(stdout, nil)
        try model()
        NSApplication.shared.setActivationPolicy(.prohibited)
        DeskTheme.dark.apply(to: NSApp, saveTo: nil)
        let root = kdFM.temporaryDirectory.appendingPathComponent("KiteData-" + UUID().uuidString)
        let local = root.appendingPathComponent("Local")
        let remote = root.appendingPathComponent("Results")
        defer { try? kdFM.removeItem(at: root) }
        for path in [local, remote] { try kdFM.createDirectory(at: path, withIntermediateDirectories: true) }
        var data =
            "header\tWebServer\tScheduler\tWorkerPool\tTaskQueue\tReport Service\tGateway\tRouter\tCache\tStorage\r\n"
        for i in 1...180 {
            let prefix = String(format: "LogEntry%06d", i)
            let a = i * 7912 + 94817
            let values = (0..<9).map { j -> String in String((a + j * 17773) % 690021) }
            data += ([prefix + "|log_id=LOG-zone01|section=record"] + values).joined(separator: "\t") + "\r\n"
        }
        let tsv = Data(("\u{feff}" + data).utf8)
        try tsv.write(to: remote.appendingPathComponent("metrics.tsv"))
        let localText = "team   ticket  count\nDemo   A013     09\nTest   A014     20\n"
        try Data(localText.utf8).write(to: local.appendingPathComponent("tickets.txt"))
        try Data("item,rate\r\nfirst,1.00\r\n".utf8).write(to: local.appendingPathComponent("metrics.csv"))
        let desk = Desk(size: NSSize(width: 1320, height: 774), testing: true)
        defer { desk.finish() }
        desk.installMenu()
        desk.terminalShown = false
        desk.rightWidth = 279
        desk.chatProportion = 0.33
        desk.openFolder(local.path, reveal: false)
        desk.navShown = false
        if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") { desk.brand.image = icon }
        let seed = SSHProfile(
            name: "Gateway", host: "192.0.2.1", user: "demo", port: 22, identity: "", folder: "~",
            nodes: [SSHNode(name: "node02", host: "node02", nestedSSH: true)])
        desk.makeFileStore = { _ in Store(SFTPClient(testRoot: remote), title: "node02") }
        desk.connect(seed.forNode(seed.nodes[0]))
        func flush() {
            desk.root.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.045))
            desk.root.layoutSubtreeIfNeeded()
        }
        func wait(_ name: String, _ test: () -> Bool) throws {
            let end = Date().addingTimeInterval(8)
            while !test() && Date() < end { flush() }
            try check(test(), name)
            flush()
        }
        try wait("SFTP directory") { desk.remoteTree.rows.contains { $0.node.name == "metrics.tsv" } }
        func open(_ b: Browser, _ file: String) throws -> Buffer {
            guard let index = b.rows.firstIndex(where: { $0.node.name == file }) else {
                throw KError("file not listed " + file)
            }
            b.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            guard let action = b.table.doubleAction, b.table.sendAction(action, to: b.table.target) else {
                throw KError("action missing")
            }
            try wait("double-click " + file) { desk.tabs.current?.title == file }
            return desk.tabs.current!
        }
        let txt = try open(desk.left, "tickets.txt")
        guard let textPane = txt.dataPane else { throw KError("TXT toggle missing") }
        try check(!textPane.dataMode, "TXT defaults to text")
        textPane.showData()
        flush()
        try check(
            textPane.grid.sheet?.separator == .space && textPane.grid.rows == 2 && !txt.dirty,
            "text to data, edit flag unchanged")
        textPane.changeSeparator(.comma)
        try check(textPane.grid.columns == 1, "manual separator")
        textPane.changeSeparator(nil)
        textPane.toggleHeader()
        try check(textPane.grid.rows == 3 && !txt.dirty, "toggle header without editing")
        textPane.toggleHeader()
        try check(
            textPane.apply(.edit(0, 2, "007")) && txt.editor.text.contains("     007\n") && txt.dirty,
            "edit updates raw text")
        flush()
        textPane.history(false)
        flush()
        try check(
            txt.editor.text == localText && textPane.grid.sheet?.value(1, 2) == "09",
            "undo from data mode updates both views")
        textPane.history(true)
        flush()
        try check(txt.editor.text.contains("007"), "redo data edit")
        textPane.showText()
        txt.editor.selectedRange = NSRange(location: 0, length: 4)
        txt.editor.insertSnippet("field")
        textPane.showData()
        try check(textPane.grid.sheet?.value(0, 0) == "field", "text edit reflected in grid")
        desk.tabs.save()
        try wait("local data save") { !txt.saving && !txt.dirty }
        try check(
            try String(contentsOf: local.appendingPathComponent("tickets.txt"), encoding: .utf8) == txt.editor.text,
            "local text bytes")
        let csv = try open(desk.left, "metrics.csv")
        try check(csv.dataPane?.dataMode == true && csv.dataPane?.grid.base == 1, "CSV data default")
        let file = try open(desk.remoteTree, "metrics.tsv")
        let pane = file.dataPane!
        let g = pane.grid
        try check(g.rows == 180 && g.columns == 10 && file.bom && !file.dirty, "remote TSV data default and BOM")
        try check(textPane.grid.sheet == nil && csv.dataPane?.grid.sheet == nil, "inactive data indexes released")
        func drag(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let pt = g.convert(
                    NSPoint(x: type == .leftMouseDown ? x : x + dx, y: type == .leftMouseDown ? y : y + dy), to: nil
                )
                let e = NSEvent.mouseEvent(
                    with: type, location: pt, modifierFlags: [], timestamp: 0,
                    windowNumber: desk.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                )!
                if type == .leftMouseDown { g.mouseDown(with: e) }
                if type == .leftMouseDragged { g.mouseDragged(with: e) }
                if type == .leftMouseUp { g.mouseUp(with: e) }
            }
            flush()
        }
        let w = g.measuredColumn(0)
        drag(49 + w, 13, -44, 0)
        drag(22, 54, 0, 9)
        try check(
            g.measuredColumn(0) == w - 44 && g.measuredRow(0) == 34 && !file.dirty,
            "resize row and column without source changes")
        g.select(4, 2)
        desk.notice?.cancel()
        desk.notice = nil
        desk.crumb.textColor = Ink.dim
        desk.syncEditor()
        desk.arrange()
        flush()
        for i in [1, 2] where CommandLine.arguments.count > i {
            if i == 2 {
                DeskTheme.light.apply(to: NSApp, saveTo: nil)
                flush()
            }
            let view = desk.root
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: CommandLine.arguments[i]))
        }
        drag(22, 41, 0, 62)
        try check(g.sheet?.value(3, 0).hasPrefix("LogEntry000001") == true && file.dirty, "row drag")
        drag(49 + w - 44 + 15, 14, g.measuredColumn(1), 0)
        try check(g.sheet?.value(0, 1) == "Scheduler", "column drag reorders header and records")
        g.addRow()
        try check(g.rows == 181, "insert row")
        g.deleteRow()
        try check(g.rows == 180, "delete row")
        g.beginEdit(0, 1)
        guard let field = g.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw KError("inline editor did not appear")
        }
        if let edit = field.currentEditor() as? NSTextView {
            edit.string = "00055"
        } else {
            field.stringValue = "00055"
        }
        desk.tabs.save()
        try wait("SFTP save commits active editor") { !file.dirty && !file.saving }
        let saved = try Data(contentsOf: remote.appendingPathComponent("metrics.tsv"))
        try check(
            saved == Data(("\u{feff}" + file.editor.text).utf8) && g.sheet?.value(1, 1) == "00055"
                && file.editor.text.hasSuffix("\r\n"), "SFTP BOM, edited cell and CRLF round-trip")
        try check(desk.disconnect(), "release remote data tab")
    }
}
