import AppKit
import CoreText

extension DesktopTest {
    @MainActor static func verifyFonts(_ desk: Desk) {
        for tree in [true, false] {
            let browser = Browser(tree: tree)
            browser.showDetails = true
            browser.place(0, 0, 240, 130)
            let path = "/" + String(repeating: "长目录名", count: 25)
            browser.rows = [FileRow(node: Node(path, true), depth: 10, open: false)]
            browser.reload()
            browser.layoutSubtreeIfNeeded()
            precondition(browser.col.width > browser.W && browser.table.frame.width > browser.W)
            if tree {
                precondition(browser.inset(2) - browser.inset(1) == browser.space && browser.arrowWidth == 10 + browser.space)
            }
            browser.scroll.contentView.scroll(to: NSPoint(x: 48, y: 0))
            precondition(browser.scroll.contentView.bounds.minX == 48 && browser.scroll.horizontalScroller?.isHidden == false)
        }
        print("PASS directory indent and draggable horizontal overflow")
        let directory = "/Applications/IntelliJ IDEA.app/Contents/jbr/Contents/Home/lib/fonts/"
        let faces = [
            (face(13), "Inter-Regular.otf", "PingFangSC-Regular"),
            (face(13, .medium), "Inter-SemiBold.otf", "PingFangSC-Semibold"),
            (codeFace(), "JetBrainsMono-Regular.ttf", "PingFangSC-Regular"),
            (codeFace(13, .bold), "JetBrainsMono-Bold.ttf", "PingFangSC-Semibold"),
        ]
        for (font, file, cjk) in faces {
            let name = (file as NSString).deletingPathExtension
            if kdFM.isReadableFile(atPath: directory + file) || NSFont(name: name, size: 13) != nil {
                precondition(font.fontName == name, font.fontName)
            }
            let mixed = NSAttributedString(string: "RepublicIDE 123 远程目录", attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(mixed)
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            let names = runs.map { (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as! NSFont }
                .map { $0.fontName }
            precondition(names.contains(font.fontName), names.description)
            if NSFont(name: cjk, size: 13) != nil { precondition(names.contains(cjk), names.description) }
        }
        let ui = [face(13).fontName, face(13, .medium).fontName]
        for font in [
            WorkType.body, WorkType.figures, WorkType.detail, WorkType.heading,
            desk.nav.locator.field.font!, desk.type.font!, desk.projectMenu.f, desk.toolEditor.f,
        ] {
            precondition(ui.contains(font.fontName), font.fontName)
        }
        let editor = CodeEditor()
        let scroll = editor.subviews.compactMap { $0 as? NSScrollView }.first
        let font = (scroll?.documentView as? NSTextView)?.font
        precondition(font?.fontName == codeFace(14).fontName && font?.isFixedPitch == true)
        precondition(codeFace(13, .bold).isFixedPitch && codeFace(16.5).pointSize == 16.5)
        print("PASS UI, editor and Chinese font runs", faces.map { $0.0.fontName })
    }

    @MainActor static func fileActions(_ desk: Desk, local: Bool, preview: () throws -> Void) throws {
        let b = local ? desk.left : desk.right
        let tree = local ? desk.project : desk.remoteTree
        let fs = local ? desk.local : desk.remote!
        let deletion = local ? "移到废纸篓…" : "删除…"
        let side = local ? "local" : "remote"
        let cwd = b.folder
        let root = tree.folder
        let original = desk.tabs.current!
        let fm = FileManager.default
        precondition(!b.table.isHiddenOrHasHiddenAncestor && b.store === fs && tree.store === fs)
        let prior = desk.promptForPath
        let priorConfirm = desk.confirmRemoteDeletion
        let priorReview = desk.confirmDirectoryChange
        var approve = false, reviews = [String]()
        desk.confirmDirectoryChange = { _, detail, action in
            precondition(!local && detail.contains(fs.title))
            reviews.append(action)
            return approve
        }
        let priorTrash = desk.confirmTrash
        let trashBin = fm.temporaryDirectory.appendingPathComponent("RepublicIDE-Transitory-" + UUID().uuidString)
        if local {
            try fm.createDirectory(at: trashBin, withIntermediateDirectories: false)
            Store.testTrashLocal = { url in
                precondition(url.path.hasPrefix(root + "/") && url.lastPathComponent == "项目 01")
                try fm.moveItem(at: url, to: trashBin.appendingPathComponent(UUID().uuidString))
            }
        }
        defer {
            desk.promptForPath = prior
            desk.confirmRemoteDeletion = priorConfirm
            desk.confirmDirectoryChange = priorReview
            desk.confirmTrash = priorTrash
            Store.testTrashLocal = nil
            if local { try? fm.removeItem(at: trashBin) }
        }
        var typed: String?
        desk.promptForPath = { _, _, _, _ in
            guard let value = typed else { fatalError("Unexpected input prompt") }
            typed = nil
            return value
        }
        var confirm = false
        var confirmations = 0
        desk.confirmTrash = { title, details in
            precondition(local && title.contains("废纸篓") && details.contains("项目 01"))
            confirmations += 1
            return confirm
        }
        desk.confirmRemoteDeletion = { title, details in
            precondition(!local)
            precondition(title.contains("永久删除") && details.contains("无法撤销"))
            confirmations += 1
            return confirm
        }
        func settled(_ title: String, _ condition: () -> Bool) throws {
            let until = Date().addingTimeInterval(6)
            while desk.fileBatch != nil || b.isLoading || tree.isLoading || !tree.pending.isEmpty || !condition() {
                if Date() > until {
                    throw KError(
                        "Timed out " + title + " " + desk.bottom.messages.prefix(4).joined(separator: " | "))
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            }
            print("PASS", side, title)
        }
        func select(_ view: Browser, _ paths: [String]) {
            let rows = IndexSet(view.rows.indices.filter { paths.contains(view.rows[$0].node.path) })
            precondition(rows.count == paths.count, paths.description)
            view.table.selectRowIndexes(rows, byExtendingSelection: false)
            precondition(desk.window.makeFirstResponder(view.table))
        }
        func command(_ view: Browser, _ title: String) {
            let menu = desk.fileMenu(view)!
            let idx = menu.indexOfItem(withTitle: title)
            precondition(idx >= 0 && menu.items[idx].isEnabled, title)
            menu.performActionForItem(at: idx)
        }
        func key(_ view: Browser, _ char: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods,
                timestamp: 0, windowNumber: desk.window.windowNumber, context: nil,
                characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!
            precondition(view.table.performKeyEquivalent(with: event), "shortcut " + char)
        }
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }
        precondition(desk.left.table.responds(to: NSSelectorFromString("copy:")))
        precondition(b.table.responds(to: NSSelectorFromString("copy:")))
        select(b, [])
        if !local {
            typed = "取消创建"
            key(b, "N", 45, [.command, .shift])
            precondition(reviews == ["新建文件夹"] && !exists(cwd + "/取消创建"))
            approve = true
        }
        typed = "项目 01"
        key(b, "N", 45, [.command, .shift])
        let folder = cwd + "/项目 01"
        let fresh = folder + "/分析.txt"
        let renamed = folder + "/统计.txt"
        try settled("new directory via keyboard") { b.rows.contains { $0.node.path == folder } }
        select(b, [folder])
        typed = "分析.txt"
        command(b, "新建文件…")
        try settled("new file in selection and open") { desk.tabs.current?.path == fresh }
        let buffer = desk.tabs.current!
        buffer.editor.insertSnippet("hello 汉字")
        desk.tabs.save()
        try settled("new file saved") { !buffer.dirty && !buffer.saving }
        desk.showTransfer()
        b.navigate(folder)
        try settled("navigate to child") { b.folder == folder && b.count == 1 }
        select(b, [fresh])
        typed = "统计.txt"
        key(b, "\u{f705}", 120, [])
        try settled("F2 rename + update open buffer") {
            buffer.path == renamed && exists(renamed) && !exists(fresh)
        }
        select(b, [renamed])
        key(b, "c", 8, [.command])
        precondition(desk.fileClipboard?.nodes.first?.path == renamed)
        key(b, "v", 9, [.command])
        let duplicate = folder + "/统计 副本.txt"
        try settled("copy without replacing original") { exists(renamed) && exists(duplicate) && b.count == 2 }
        let actual = try String(contentsOfFile: duplicate, encoding: .utf8)
        precondition(actual == "hello 汉字")
        select(b, [renamed, duplicate])
        command(b, "剪切")
        precondition(b.cutPaths.count == 2 && tree.cutPaths.count == 2 && exists(duplicate))
        key(b, "\u{1b}", 53, [])
        precondition(b.cutPaths.isEmpty && desk.fileClipboard == nil)
        key(b, "x", 7, [.command])
        select(tree, [root])
        command(tree, "粘贴并移动到此处")
        let moved = root + "/统计.txt"
        let moved2 = root + "/统计 副本.txt"
        try settled("multi-cut between transfer pane and sidebar") {
            buffer.path == moved && b.count == 0 && exists(moved2) && !exists(duplicate)
        }
        precondition(desk.fileClipboard == nil && b.cutPaths.isEmpty)
        select(tree, [moved, moved2])
        typed = folder
        command(tree, "移动到…")
        try settled("move to absolute directory") { buffer.path == renamed && exists(duplicate) && b.count == 2 }
        desk.tabs.close(buffer)
        desk.tabs.choose(original)
        select(tree, [folder])
        command(tree, "复制")
        select(tree, [root])
        key(tree, "v", 9, [.command])
        let copied = root + "/项目 01"
        try settled("recursive clipboard copy") { exists(copied + "/统计.txt") && exists(copied + "/统计 副本.txt") }
        select(tree, [copied])
        // A failed preflight must leave both the existing target and the source intact.
        let duplicateTree = tree.selected[0]
        let conflict = FileBatch(.move(cwd), [duplicateTree]).run(fs)
        precondition(conflict.error != nil && conflict.finished.isEmpty && exists(renamed) && exists(copied))
        let selfMove = FileBatch(.move(copied), [duplicateTree]).run(fs)
        precondition(selfMove.error != nil && exists(copied))
        let pending = FileBatch(.delete, [duplicateTree], protectedPaths: [copied + "/统计.txt"]).run(fs)
        precondition(pending.error != nil && exists(copied))
        let stopped = FileBatch(.delete, [duplicateTree])
        stopped.cancel()
        precondition(stopped.run(fs).error != nil && exists(copied))
        print("PASS move collision, self-nesting, unfinished transfer and early cancellation")
        command(tree, "剪切")
        select(tree, [cwd])
        try preview()
        key(tree, "\u{1b}", 53, [])
        select(tree, [copied])
        key(tree, "\u{7f}", 51, [.command])
        precondition(confirmations == 1 && exists(copied) && desk.fileBatch == nil)
        confirm = true
        select(tree, [copied, folder])
        command(tree, deletion)
        try settled("cancel then delete two trees, recover current path") {
            confirmations == 2 && !exists(copied) && !exists(folder) && b.folder == cwd && b.count == 3
        }
        precondition(exists(original.path) && desk.tabs.current === original)
        if !local {
            precondition(Set(["新建文件夹", "新建文件", "重命名", "复制", "移动"]).isSubset(of: Set(reviews)))
        }
        if local {
            let contents = try fm.contentsOfDirectory(at: trashBin, includingPropertiesForKeys: nil)
            precondition(contents.count == 2)
            for dir in contents {
                let text = try String(contentsOf: dir.appendingPathComponent("统计.txt"), encoding: .utf8)
                precondition(text == "hello 汉字")
            }
        }
        select(b, [cwd + "/summary.py"])
        command(b, "复制")
        precondition(desk.fileClipboard?.store === fs)
        let p = b.table.convert(NSPoint(x: 15, y: b.table.rect(ofRow: 0).midY), to: nil)
        let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: p, modifierFlags: [],
            timestamp: 0, windowNumber: desk.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1)!
        let menu = b.table.menu(for: event)!
        for title in ["复制", "剪切", "粘贴到此处", "移动到…", "重命名…", deletion, "新建文件…", "新建文件夹…"] {
            precondition(menu.item(withTitle: title)?.isEnabled == true, title)
        }
        precondition(b.selected.first?.path == b.rows[0].node.path)
        print("PASS", side, "secondary click selects row and exposes all actions")
        if local {
            precondition(desk.fileMenu(desk.right)?.item(withTitle: "粘贴到此处")?.isEnabled == false)
        }
    }
}
