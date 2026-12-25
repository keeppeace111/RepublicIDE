import AppKit

// Only the drag manager is simulated. AppKit provides the source writers and
// the fixture passes their NSPasteboardItems through NSDraggingInfo without
// a system pasteboard service. No events leave this temporary test window.
private final class FileDropFixture: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let items: [NSPasteboardWriting]
    let draggingSource: Any?
    let draggingDestinationWindow: NSWindow?
    let draggingSequenceNumber: Int
    let draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation = NSPoint.zero
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(
        _ board: NSPasteboard, items: [NSPasteboardWriting], source: NSTableView, destination: NSWindow?,
        sequence: Int
    ) {
        self.items = items
        draggingPasteboard = board
        draggingSource = source
        draggingDestinationWindow = destination
        draggingSequenceNumber = sequence
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
        classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        var stop = ObjCBool(false)
        for (index, item) in items.enumerated() {
            block(NSDraggingItem(pasteboardWriter: item), index, &stop)
            if stop.boolValue { break }
        }
    }
}

extension DesktopTest {
    @MainActor static func dragFiles(_ desk: Desk) throws {
        let left = desk.left
        let right = desk.right
        let localTree = desk.project
        let remoteTree = desk.remoteTree
        let queue = desk.bottom.queue
        let fm = FileManager.default
        let baseL = left.folder
        let baseR = right.folder
        let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        guard desk.demo, let remote = desk.remote, remote === right.store, desk.local === left.store,
            [baseL, baseR].allSatisfy({
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path.hasPrefix(tmp) && leaf($0) == "scripts"
            }), baseL != baseR, desk.activeProfile?.host == "fixture.test",
            !queue.hasRunning
        else { throw KError("Drag test requires the isolated DesktopTest fixture") }
        let localOpen = localTree.openPaths
        let remoteOpen = remoteTree.openPaths
        let navShown = desk.navShown
        let originalConflict = queue.conflict
        var boards: [NSPasteboard] = []
        defer {
            for board in boards { board.releaseGlobally() }
            queue.conflict = originalConflict
            if desk.navShown != navShown { desk.toolProject.fired() }
        }
        // Never bring up a conflict sheet or overwrite a file, even if a
        // regression sends the drop to the wrong place.
        queue.conflict = { _ in 3 }
        desk.showTransfer()
        if !desk.navShown { desk.toolProject.fired() }
        desk.root.layoutSubtreeIfNeeded()
        let all = [left, right, localTree, remoteTree]
        func check(_ condition: Bool, _ reason: String) throws {
            if !condition { throw KError("Drag: " + reason) }
        }
        func wait(_ label: String, _ additional: () -> Bool = { true }) throws {
            let limit = Date().addingTimeInterval(7)
            while queue.hasRunning || all.contains(where: { $0.isLoading || !$0.pending.isEmpty }) || !additional()
            {
                if Date() >= limit {
                    throw KError(
                        "Drag timeout: " + label + " " + desk.bottom.messages.prefix(3).joined(separator: " | "))
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.015))
            }
            desk.root.layoutSubtreeIfNeeded()
        }
        try wait("initial lists")
        let tag = "Drag-" + UUID().uuidString
        let local = mergePath(baseL, tag)
        let server = mergePath(baseR, tag)
        let a = local + "/上传 01.bin"
        let b = local + "/上传 02.txt"
        let c = server + "/下载 01.bin"
        let d = server + "/下载 02.txt"
        let upload = local + "/本地文件夹"
        let download = server + "/远程文件夹"
        let incomingL = local + "/本地接收"
        let incomingR = server + "/远程接收"
        let marker = "保留.txt"
        let payload = Data((0..<70001).map { UInt8(truncatingIfNeeded: $0 * 13) })
        func write(_ path: String, _ data: Data) throws {
            try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        for root in [local, server] { try fm.createDirectory(atPath: root, withIntermediateDirectories: false) }
        for dest in [incomingL, incomingR] {
            try fm.createDirectory(atPath: dest, withIntermediateDirectories: false)
            try write(dest + "/" + marker, Data("keep".utf8))
        }
        for (i, path) in [a, b, c, d].enumerated() {
            var data = Data("payload \(i)\n".utf8)
            if i % 2 == 0 { data.append(payload) }
            try write(path, data)
        }
        for (i, dir) in [upload, download].enumerated() {
            try fm.createDirectory(atPath: dir + "/二级/空目录", withIntermediateDirectories: true)
            try write(dir + "/二级/文件.bin", payload + Data([UInt8(i)]))
            try write(dir + "/.隐藏.txt", Data("hidden \(i)".utf8))
        }
        left.navigate(local)
        right.navigate(server)
        localTree.openPaths.formUnion([baseL, local, incomingL])
        remoteTree.openPaths.formUnion([baseR, server, incomingR])
        localTree.refresh()
        remoteTree.refresh()
        func has(_ b: Browser, _ path: String) -> Bool { b.rows.contains { $0.node.path == path } }
        try wait("expose test directories") {
            has(localTree, incomingL + "/" + marker) && has(remoteTree, incomingR + "/" + marker)
                && has(left, a) && has(right, c)
        }
        func find(_ path: String, in source: Browser) throws -> Int {
            guard let i = source.rows.firstIndex(where: { $0.node.path == path }) else {
                throw KError("Drag missing fixture entry: " + path)
            }
            return i
        }
        func make(_ source: Browser, _ paths: [String], _ dest: Browser) throws -> FileDropFixture {
            let rows = try paths.map { try find($0, in: source) }
            source.table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
            let writers: [NSPasteboardWriting] = try rows.map { i in
                guard let writer = source.tableView(source.table, pasteboardWriterForRow: i) else {
                    throw KError("Drag could not create pasteboard writer")
                }
                return writer
            }
            let board = NSPasteboard.withUniqueName()
            boards.append(board)
            try check(
                writers.count == paths.count && writers.allSatisfy { $0 is NSPasteboardItem }, "drag item count")
            return FileDropFixture(
                board, items: writers, source: source.table, destination: dest.window, sequence: boards.count)
        }
        func validate(
            _ drag: FileDropFixture, _ target: Browser, _ row: Int,
            _ op: NSTableView.DropOperation = .on
        ) -> NSDragOperation {
            if target.rows.indices.contains(row) {
                target.table.scrollRowToVisible(row)
                let rect = target.table.rect(ofRow: row)
                drag.draggingLocation = target.table.convert(NSPoint(x: 14, y: rect.midY), to: nil)
            } else {
                drag.draggingLocation = target.table.convert(
                    NSPoint(x: 14, y: target.table.bounds.maxY + 1), to: nil)
            }
            return target.tableView(target.table, validateDrop: drag, proposedRow: row, proposedDropOperation: op)
        }
        func accept(
            _ drag: FileDropFixture, _ target: Browser, _ row: Int,
            _ op: NSTableView.DropOperation = .on
        ) -> Bool {
            target.tableView(target.table, acceptDrop: drag, row: row, dropOperation: op)
        }

        let historyCount = queue.jobs.count
        let same = try make(left, [a], localTree)
        try check(validate(same, localTree, -1).isEmpty && !accept(same, localTree, -1), "same-side drop accepted")
        let staleTarget = try make(left, [a], right)
        try check(validate(staleTarget, right, -1) == .copy, "blank target not recognized")
        right.navigate(incomingR)
        try wait("target navigation") { right.folder == incomingR }
        try check(!accept(staleTarget, right, -1), "accepted after destination changed")
        right.navigate(server)
        try wait("target restored") { right.folder == server }
        let reordered = try make(left, [a], right)
        let oldRow = try find(incomingR, in: right)
        try check(validate(reordered, right, oldRow) == .copy, "directory target not recognized")
        right.filter = leaf(download)
        try check(!has(right, incomingR) && !accept(reordered, right, oldRow), "drop followed a changed row")
        right.filter = ""
        let staleSource = try make(right, [c], left)
        try check(validate(staleSource, left, -1) == .copy, "valid drag before reset")
        right.reset()
        try check(!accept(staleSource, left, -1), "drag from a disconnected source")
        right.navigate(server, using: remote)
        try wait("source restored") { right.folder == server && right.store === remote }
        try check(
            validate(staleSource, left, -1).isEmpty && !accept(staleSource, left, -1), "drag survived reconnect")
        try check(queue.jobs.count == historyCount, "stale drag added a job")
        print("PASS drag rejects same endpoint, moved target and stale remote session")

        func transfer(
            _ name: String, _ from: Browser, _ paths: [String], _ to: Browser, _ row: Int,
            _ folder: String, op: NSTableView.DropOperation = .on, reorder: Bool = false
        ) throws {
            let count = queue.jobs.count
            let info = try make(from, paths, to)
            if reorder {
                let previous = try find(paths[0], in: from)
                from.filter = leaf(upload)
                try check(
                    !has(from, paths[0]) && (previous >= from.count || from.rows[previous].node.path != paths[0]),
                    "source rows did not change")
            }
            try check(validate(info, to, row, op) == .copy, name + " failed validation")
            try check(accept(info, to, row, op), name + " refused")
            if reorder { from.filter = "" }
            try wait(name)
            let new = Array(queue.jobs.dropFirst(count))
            try check(new.count == paths.count, name + " wrong queue count")
            for path in paths {
                let output = mergePath(folder, leaf(path))
                guard let job = new.first(where: { $0.item.path == path }) else {
                    throw KError(name + " source snapshot lost")
                }
                try check(
                    job.upload == (from.store === desk.local) && job.dest == output && job.store === remote,
                    name + " wrong endpoint or destination")
                try check(job.state == .done, name + " " + job.state.rawValue + " " + job.detail)
                let files = job.item.dir ? ["/二级/文件.bin", "/.隐藏.txt"] : [""]
                for suffix in files {
                    let original = try Data(contentsOf: URL(fileURLWithPath: path + suffix))
                    let actual = try Data(contentsOf: URL(fileURLWithPath: output + suffix))
                    try check(original == actual && !original.isEmpty, name + " altered bytes or missing source")
                }
                if job.item.dir {
                    for p in [path, output] {
                        var isDir = ObjCBool(false)
                        try check(
                            fm.fileExists(atPath: p + "/二级/空目录", isDirectory: &isDir) && isDir.boolValue,
                            name + " missing empty directory")
                    }
                }
            }
            try check(desk.transferShown, name + " switched away from active surface")
            print("PASS drag " + name)
        }
        try transfer(
            "multiple files to blank remote list after source reorder", left, [a, b], right, -1, server,
            reorder: true)
        try transfer("multiple files to blank local list", right, [c, d], left, left.count, local, op: .above)
        try transfer(
            "upload nested tree to remote directory", localTree, [upload], remoteTree,
            find(incomingR, in: remoteTree), incomingR)
        try transfer(
            "download nested tree onto file's parent", remoteTree, [download], localTree,
            find(incomingL + "/" + marker, in: localTree), incomingL)
        try transfer(
            "upload from local tree to remote list folder", localTree, [a], right, find(incomingR, in: right),
            incomingR
        )
        try transfer(
            "download from remote list to local tree folder", right, [c], localTree, find(incomingL, in: localTree),
            incomingL)
        for path in [incomingL, incomingR] {
            let original = try Data(contentsOf: URL(fileURLWithPath: path + "/" + marker))
            try check(original == Data("keep".utf8), "dropped on top of preexisting file")
        }

        left.navigate(baseL)
        right.navigate(baseR)
        try wait("leave fixture") { left.folder == baseL && right.folder == baseR }
        for path in [local, server] { try fm.removeItem(atPath: path) }
        localTree.openPaths = localOpen
        remoteTree.openPaths = remoteOpen
        for browser in all { browser.refresh() }
        try wait("restore original scripts folders") {
            left.count == 3 && right.count == 3 && !has(localTree, local) && !has(remoteTree, server)
        }
        queue.prune()
        try check(queue.jobs.isEmpty, "fixture queue was not fully pruned")
        print("PASS drag cleanup, navigation and queue reset")
    }
}
