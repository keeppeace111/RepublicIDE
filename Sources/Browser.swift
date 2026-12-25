import AppKit

struct FileRow {
    let node: Node
    let depth: Int
    let open: Bool
}
// One SFTP listing already includes size and modification time. Only format
// visible rows, without per-file stats or recursive folder-size requests.
struct ListingDetails {
    let width: CGFloat
    var compact: Bool { width < 405 }
    var font: NSFont { compact ? face(11) : WorkType.figures }
    private var gap: CGFloat { compact ? 7 : 13 }
    private var inset: CGFloat { compact ? 9 : 13 }
    private var scale: CGFloat {
        let normal: CGFloat = compact ? 11 : 12
        return max(1, 1 + CGFloat(DeskType.current.ui - 13) / normal)
    }
    var sizeWidth: CGFloat { width < 130 ? 0 : ceil((compact ? 43 : 76) * scale) }
    var dateWidth: CGFloat { width < 175 ? 0 : (width < 220 ? 37 : ceil((compact ? 74 : 123) * scale)) }
    var dateX: CGFloat { max(0, width - inset - dateWidth) }
    var sizeX: CGFloat { max(0, dateX - (dateWidth > 0 ? gap : 0) - sizeWidth) }
    var nameEnd: CGFloat { max(0, sizeX - (sizeWidth > 0 ? gap : 0)) }

    func placeHeadings(_ name: NSTextField, _ size: NSTextField, _ date: NSTextField, y: CGFloat) {
        name.place(12, y, nameEnd - 12, 19)
        size.isHidden = sizeWidth == 0
        size.place(sizeX, y, sizeWidth, 19)
        date.isHidden = dateWidth == 0
        date.stringValue = width < 220 ? "修改" : "修改时间"
        date.place(dateX, y, dateWidth, 19)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")
        d.timeZone = .autoupdatingCurrent
        d.dateFormat = format
        return d
    }
    static let stamp = formatter("yyyy-MM-dd HH:mm")
    private static let short = formatter("MM-dd HH:mm")
    private static let day = formatter("MM-dd")
    private static let time = formatter("HH:mm")
    private static let precise = formatter("yyyy-MM-dd HH:mm:ss")
    static func date(_ n: Node) -> String { n.modified.map { stamp.string(from: $0) } ?? "—" }
    static func size(_ n: Node) -> String {
        guard !n.dir, !n.link else { return "" }
        return n.size < 1000 ? String(n.size) + " B" : formatBytes(n.size)
    }
    func displayDate(_ n: Node) -> String {
        guard let date = n.modified else { return "—" }
        if !compact { return Self.date(n) }
        if width >= 220 { return Self.short.string(from: date) }
        return (Calendar.current.isDateInToday(date) ? Self.time : Self.day).string(from: date)
    }
    func displaySize(_ n: Node) -> String {
        guard !n.dir, !n.link else { return "" }
        if !compact { return Self.size(n) }
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var value = Double(n.size)
        var unit = 0
        while value >= 999.5 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let tenths = Int((value * 10).rounded())
        let number = tenths < 100 && tenths % 10 != 0 ? "\(tenths / 10).\(tenths % 10)" : String(Int(value.rounded()))
        return number + units[unit]
    }
    static func tip(_ n: Node) -> String {
        var parts = [n.path]
        if n.link { parts.append("符号链接") }
        else if !n.dir { parts.append("\(n.size) 字节") }
        if let date = n.modified { parts.append("修改时间 " + precise.string(from: date)) }
        return parts.joined(separator: "\n")
    }
}
private let dragType = NSPasteboard.PasteboardType("app.kitedesk.files-internal")
private final class FileRowView: NSTableRowView {
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1), xRadius: 4, yRadius: 4)
        Ink.blue.withAlphaComponent(0.24).setFill()
        box.fill()
        Ink.sky.setStroke()
        box.lineWidth = 1.5
        box.stroke()
    }
}
private final class Painted: NSView {
    override var isFlipped: Bool { true }
    var render: ((NSRect) -> Void)?
    override func draw(_ dirty: NSRect) { render?(bounds) }
}
final class FileTable: NSTableView {
    var rightMenu: (() -> NSMenu?)?
    var enter: (() -> Void)?
    var goBack: (() -> Void)?
    private(set) var modifyingSelection = false
    private var fileBrowser: Browser? {
        guard let b = delegate as? Browser, b.store != nil else { return nil }
        return b
    }

    // The transfer queue shares this table class but must not intercept Edit actions.
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(copy(_:)) || selector == #selector(cut(_:)) || selector == #selector(paste(_:)) {
            return fileBrowser?.onFileCommand != nil
        }
        return super.responds(to: selector)
    }

    @discardableResult private func dispatchFile(_ command: FileCommand) -> Bool {
        guard let send = fileBrowser?.onFileCommand else { return false }
        send(command)
        return true
    }
    @objc func copy(_ sender: Any?) { dispatchFile(.copy) }
    @objc func cut(_ sender: Any?) { dispatchFile(.cut) }
    @objc func paste(_ sender: Any?) { dispatchFile(.paste) }

    private func fileShortcut(_ event: NSEvent) -> Bool {
        guard fileBrowser?.onFileCommand != nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let command: FileCommand
        if flags == [.command] && (event.keyCode == 51 || event.keyCode == 117) {
            command = .remove
        } else if flags == [.command, .shift] && key == "n" {
            command = .newFolder
        } else if flags.isEmpty && event.keyCode == 120 {
            command = .rename
        } else if flags.isEmpty && event.keyCode == 53 {
            command = .cancelCut
        } else if flags == [.command] && key == "c" {
            command = .copy
        } else if flags == [.command] && key == "x" {
            command = .cut
        } else if flags == [.command] && key == "v" {
            command = .paste
        } else {
            return false
        }
        return event.isARepeat || dispatchFile(command)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // NSWindow traverses even unfocused views when searching for a shortcut.
        if window?.firstResponder === self, fileShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if fileBrowser != nil && row(at: convert(event.locationInWindow, from: nil)) < 0 {
            window?.makeFirstResponder(self)
            deselectAll(nil)
            return
        }
        modifyingSelection = !event.modifierFlags.intersection([.command, .shift, .control]).isEmpty
        defer { modifyingSelection = false }
        super.mouseDown(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        if fileBrowser != nil { window?.makeFirstResponder(self) }
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        if row < 0 { deselectAll(nil) }
        return rightMenu?()
    }
    override func keyDown(with event: NSEvent) {
        if fileShortcut(event) { return }
        switch event.keyCode {
        case 36, 76: enter?()
        case 123 where event.modifierFlags.contains(.command): goBack?()
        default: super.keyDown(with: event)
        }
    }
}
class Grid: Deck, NSTableViewDelegate, NSTableViewDataSource {
    let table = FileTable()
    let scroll = NSScrollView()
    var count: Int { 0 }
    func documentWidth(_ width: CGFloat) -> CGFloat { width }
    var col = NSTableColumn(identifier: .init("files"))
    init(color: C, rowHeight: CGFloat) {
        super.init(color)
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = color
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = false
        table.selectionHighlightStyle = .regular
        table.focusRingType = .none
        table.delegate = self
        table.dataSource = self
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        col.resizingMask = .autoresizingMask
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        add(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        scroll.place(0, 0, W, H)
        let w = documentWidth(max(1, scroll.contentSize.width))
        if col.width != w { col.width = w }
        if table.columnAutoresizingStyle == .noColumnAutoresizing {
            if table.frame.width != w { table.setFrameSize(NSSize(width: w, height: table.frame.height)) }
        } else {
            table.sizeLastColumnToFit()
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { count }
    func paint(_ n: Int, _ r: NSRect) {}
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let v = tableView.makeView(withIdentifier: id, owner: nil) as? Painted ?? Painted()
        v.identifier = id
        v.render = { [weak self] rect in self?.paint(row, rect) }
        v.needsDisplay = true
        return v
    }
    func reload() { table.reloadData() }
}
final class Browser: Grid {
    let tree: Bool
    var showDetails = false
    var onViewport: ((CGFloat, CGFloat) -> Void)?
    private(set) var space: CGFloat = 4
    private var maxNameEnd: CGFloat = 0
    private var measurement = 0
    func inset(_ depth: Int) -> CGFloat { tree ? 8 + CGFloat(depth) * space : 14 }
    var arrowWidth: CGFloat { tree ? 10 + space : 0 }

    override func documentWidth(_ width: CGFloat) -> CGFloat {
        guard !rows.isEmpty else { return width }
        guard showDetails else { return max(width, maxNameEnd + 10) }
        let compact = max(width, 240, maxNameEnd + (240 - ListingDetails(width: 240).nameEnd))
        if compact < 405 { return compact }
        return max(width, maxNameEnd + (405 - ListingDetails(width: 405).nameEnd))
    }

    func metricsChanged() {
        space = max(3, ceil((" " as NSString).size(withAttributes: [.font: WorkType.body]).width))
        table.rowHeight = max(tree ? 26 : 29, ceil(WorkType.body.pointSize) + 10)
        measure()
        table.needsDisplay = true
    }

    override func reload() {
        super.reload()
        measure()
    }

    // Measure actual glyphs in short batches, without allocating row views or
    // blocking input while a large directory is being filtered.
    private func measure() {
        measurement &+= 1
        measure(measurement, start: 0, widest: 0)
    }
    private func measure(_ token: Int, start: Int, widest: CGFloat) {
        guard token == measurement else { return }
        let end = min(start + 400, rows.count)
        let body = WorkType.body, heading = WorkType.heading
        var width = widest
        for row in rows[start..<end] {
            let text = row.node.name + (pending.contains(row.node.path) ? " …" : "")
            let font = tree && row.depth == 0 ? heading : body
            let name = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            width = max(width, inset(row.depth) + arrowWidth + 16 + space + name + 4)
        }
        if end < rows.count {
            let next = width
            DispatchQueue.main.async { [weak self] in self?.measure(token, start: end, widest: next) }
        }
        if end == rows.count || width > maxNameEnd {
            maxNameEnd = width
            needsLayout = true
        }
    }
    @objc private func viewportChanged() {
        onViewport?(col.width, scroll.contentView.bounds.minX)
    }
    override func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = super.tableView(tableView, viewFor: tableColumn, row: row)
        if showDetails && rows.indices.contains(row) {
            let entry = rows[row]
            let tip = tree && entry.depth == 0 ? entry.node.path : ListingDetails.tip(entry.node)
            cell?.toolTip = tip
            cell?.setAccessibilityLabel(tip)
        }
        return cell
    }
    var store: Store? {
        didSet {
            if store !== oldValue {
                clearDrag()
                dropTarget = nil
            }
        }
    }
    var rows = [FileRow]()
    var folder = ""
    var openPaths = Set<String>()
    var cache = [String: [Node]]()
    var pending = Set<String>()
    var epoch = 0
    var onFileCommand: ((FileCommand) -> Void)?
    var cutPaths: Set<String> = [] {
        didSet {
            guard oldValue != cutPaths else { return }
            let visible = table.rows(in: table.visibleRect)
            guard visible.location != NSNotFound else { return }
            for i in visible.location..<NSMaxRange(visible) where rows.indices.contains(i) {
                let path = rows[i].node.path
                if oldValue.contains(path) != cutPaths.contains(path) {
                    table.view(atColumn: 0, row: i, makeIfNecessary: false)?.needsDisplay = true
                }
            }
        }
    }
    var openFile: String? {
        didSet {
            guard openFile != oldValue else { return }
            let range = table.rows(in: table.visibleRect)
            guard range.location != NSNotFound else { return }
            for i in range.location..<NSMaxRange(range) where rows.indices.contains(i) {
                let path = rows[i].node.path
                if path == openFile || path == oldValue {
                    table.view(atColumn: 0, row: i, makeIfNecessary: false)?.needsDisplay = true
                }
            }
        }
    }
    var showHidden = false
    var filter = "" { didSet { flatten() } }
    var onChange: (() -> Void)?
    var onListingUpdated: (() -> Void)?
    func tableViewSelectionDidChange(_ notification: Notification) { onListingUpdated?() }
    var onError: ((String) -> Void)?
    var onOpen: ((Node, Store) -> Void)?
    var onMenu: ((Browser) -> NSMenu?)?
    var onDrop: ((Browser, [Node], String) -> Bool)?
    var empty = label("目录为空", 12, Ink.faint)
    var isLoading = false
    override var count: Int { rows.count }
    var selected: [Node] { table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].node : nil } }
    init(tree: Bool) {
        self.tree = tree
        super.init(color: tree ? Ink.frame : Ink.surface, rowHeight: tree ? 26 : 29)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        col.resizingMask = []
        col.maxWidth = 100000
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .legacy
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        metricsChanged()
        table.allowsMultipleSelection = true
        table.target = self
        table.doubleAction = #selector(activate)
        if tree { table.action = #selector(single) }
        table.rightMenu = { [weak self] in
            guard let me = self else { return nil }
            return me.onMenu?(me)
        }
        table.enter = { [weak self] in self?.activate() }
        table.goBack = { [weak self] in self?.parent() }
        table.registerForDraggedTypes([dragType])
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        add(empty)
        empty.alignment = .center
        empty.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        // A label or blank NSClipView can be the hit target when there are no rows.
        // Forward these clicks to the same table without intercepting scrollbars.
        if store != nil, target === empty || target === scroll.contentView || target === scroll {
            return table
        }
        return target
    }
    override func layout() {
        super.layout()
        viewportChanged()
        empty.place(8, tree && rows.count == 1 ? table.rowHeight + 7 : 12, W - 16, 20)
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("fileRow")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? FileRowView ?? FileRowView()
        view.identifier = id
        return view
    }

    // A refresh can completely reorder a tree during a drag. Keep the original nodes
    // in the source browser and put only opaque, connection-scoped keys on the pasteboard.
    private var dragNodes = [String: Node]()
    private var resolvedDrag: (sequence: Int, change: Int, nodes: [Node])?
    private struct DropTarget {
        let sequence: Int
        let source: ObjectIdentifier
        let change: Int
        let root: String
        let row: Int
        let operation: NSTableView.DropOperation
        let destination: String
        let highlight: Int
    }
    private var dropTarget: DropTarget?

    private func clearDrag() {
        dragNodes.removeAll()
        resolvedDrag = nil
    }
    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession,
        endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        clearDrag()
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard store != nil, !isLoading, rows.indices.contains(row) else { return nil }
        let node = rows[row].node
        guard node.path != folder, node.path.hasPrefix("/") else { return nil }
        let key = UUID().uuidString
        let item = NSPasteboardItem()
        guard item.setString(key, forType: dragType) else { return nil }
        dragNodes[key] = node
        resolvedDrag = nil
        return item
    }
    private func draggedNodes(_ info: NSDraggingInfo) -> [Node]? {
        guard !dragNodes.isEmpty else { return nil }
        // AppKit may validate the same multi-file drag on every pointer movement.
        let sequence = info.draggingSequenceNumber
        let change = info.draggingPasteboard.changeCount
        if let cached = resolvedDrag, cached.sequence == sequence, cached.change == change {
            return cached.nodes
        }
        var nodes = [Node]()
        var complete = true
        info.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) {
            [self] draggingItem, _, stop in
            guard let item = draggingItem.item as? NSPasteboardItem,
                let key = item.string(forType: dragType), let node = dragNodes[key]
            else {
                complete = false
                stop.pointee = true
                return
            }
            nodes.append(node)
        }
        guard complete, !nodes.isEmpty else { return nil }
        resolvedDrag = (sequence, change, nodes)
        return nodes
    }
    private func dragSource(_ info: NSDraggingInfo) -> (Browser, [Node])? {
        guard onDrop != nil, info.draggingSourceOperationMask.contains(.copy),
            let from = (info.draggingSource as? FileTable)?.delegate as? Browser,
            let source = from.store, let destination = store, source.remote != destination.remote,
            let nodes = from.draggedNodes(info)
        else { return nil }
        return (from, nodes)
    }
    func dropFolder(row: Int, operation: NSTableView.DropOperation) -> String? {
        guard store != nil, !isLoading, folder.hasPrefix("/"), row >= -1, row <= rows.count else { return nil }
        if row == -1 || operation == .above { return folder }
        guard rows.indices.contains(row) else { return nil }
        let node = rows[row].node
        return node.dir ? node.path : parentOf(node.path)
    }
    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        dropTarget = nil
        guard let (from, _) = dragSource(info) else { return [] }
        var hit = row
        var operation = dropOperation
        // At row edges AppKit may propose inserting between rows. Prefer the
        // actual folder under the pointer, leaving the space below the list blank.
        if operation == .above, let window = table.window, info.draggingDestinationWindow === window {
            let underMouse = table.row(at: table.convert(info.draggingLocation, from: nil))
            if underMouse >= 0 && (underMouse == row || underMouse == row - 1) {
                hit = underMouse
                operation = .on
            }
        }
        guard let path = dropFolder(row: hit, operation: operation) else { return [] }
        var highlight = -1
        if operation == .on && rows.indices.contains(hit) {
            if rows[hit].node.dir {
                highlight = hit
            } else if tree {
                highlight = rows[..<hit].lastIndex(where: { $0.node.path == path }) ?? -1
            }
        }
        dropTarget = DropTarget(
            sequence: info.draggingSequenceNumber, source: ObjectIdentifier(from),
            change: info.draggingPasteboard.changeCount, root: folder, row: hit, operation: operation,
            destination: path, highlight: highlight)
        table.setDropRow(highlight, dropOperation: .on)
        return .copy
    }
    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        defer { dropTarget = nil }
        // AppKit returns the retargeted row, which can be the parent or -1.
        // Check the originally hovered path again in case a refresh moved it.
        guard let target = dropTarget, target.sequence == info.draggingSequenceNumber,
            target.change == info.draggingPasteboard.changeCount, target.root == folder,
            let (from, nodes) = dragSource(info), target.source == ObjectIdentifier(from),
            target.destination == dropFolder(row: target.row, operation: target.operation),
            (row == target.highlight && dropOperation == .on)
                || target.destination == dropFolder(row: row, operation: dropOperation)
        else { return false }
        return onDrop?(from, nodes, target.destination) ?? false
    }
    func reset() {
        epoch += 1
        store = nil
        cutPaths.removeAll()
        folder = ""
        openPaths = []
        cache = [:]
        pending = []
        rows = []
        isLoading = false
        reload()
        empty.isHidden = true
        onChange?()
    }
    func navigate(
        _ p: String, using s: Store? = nil, expand: [String] = [], preserve: Bool = false,
        selectPath: String? = nil, fallback: String? = nil
    ) {
        guard let next = s ?? store else { return }
        epoch += 1
        let id = epoch
        isLoading = true
        pending.removeAll()
        empty.stringValue = "正在读取…"
        empty.isHidden = !rows.isEmpty
        let retained = preserve ? openPaths : Set<String>()
        next.load({ fs -> (String, [Node]) in
            let real = try fs.resolve(p)
            return (real, try fs.listing(real))
        }) { [weak self] result in
            guard let me = self, me.epoch == id else { return }
            me.isLoading = false
            switch result {
            case .success(let (dir, list)):
                me.folder = dir
                me.store = next
                if !preserve && !me.filter.isEmpty { me.filter = "" }
                me.openPaths = retained.union([dir])
                me.cache = [dir: list]
                for child in expand { me.openPaths.insert(mergePath(dir, child)) }
                me.flatten()
                if !preserve {
                    me.table.deselectAll(nil)
                    me.scroll.contentView.scroll(to: .zero)
                    if let target = selectPath, let i = me.rows.firstIndex(where: { $0.node.path == target }) {
                        me.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                        me.table.scrollRowToVisible(i)
                    } else if let target = selectPath, leaf(target).hasPrefix(".") && !me.showHidden {
                        me.onError?("已定位到父目录。请开启“显示隐藏文件”查看目标。")
                    }
                }
                me.onChange?()
            case .failure(let error):
                if let fallback, p != fallback {
                    me.navigate(fallback, using: next)
                    return
                }
                me.flatten()
                me.onError?(error.localizedDescription)
            }
        }
    }
    func refresh() { if !folder.isEmpty { navigate(folder, preserve: true) } }
    func parent() {
        guard !folder.isEmpty else { return }
        navigate(parentOf(folder))
    }
    func fetch(_ p: String) {
        guard !pending.contains(p), let s = store else { return }
        pending.insert(p)
        let id = epoch
        s.load({ try $0.listing(p) }) { [weak self] result in
            guard let me = self, me.epoch == id else { return }
            me.pending.remove(p)
            switch result {
            case .success(let list): me.cache[p] = list
            case .failure(let err):
                me.openPaths.remove(p)
                me.onError?(err.localizedDescription)
            }
            me.flatten()
        }
    }
    func flatten() {
        let selection = Set(selected.map { $0.path })
        var result = [FileRow]()
        let match = filter.trimmingCharacters(in: .whitespaces)
        func append(_ p: String, _ depth: Int) {
            guard depth < 70 else { return }
            guard let items = cache[p] else {
                fetch(p)
                return
            }
            for n in items where (showHidden || !n.name.hasPrefix(".")) {
                let expanded = tree && n.dir && openPaths.contains(n.path)
                if match.isEmpty || n.name.localizedCaseInsensitiveContains(match) {
                    result.append(FileRow(node: n, depth: depth, open: expanded))
                }
                if expanded { append(n.path, depth + 1) }
            }
        }
        if !folder.isEmpty {
            if tree { result.append(FileRow(node: Node(folder, true), depth: 0, open: openPaths.contains(folder))) }
            if !tree || openPaths.contains(folder) { append(folder, tree ? 1 : 0) }
        }
        rows = result
        reload()
        let selected = IndexSet(rows.indices.filter { selection.contains(rows[$0].node.path) })
        table.selectRowIndexes(selected, byExtendingSelection: false)
        onListingUpdated?()
        let filteredTree = tree && rows.count == 1 && !match.isEmpty
        empty.isHidden = (!rows.isEmpty && !filteredTree) || store == nil
        empty.stringValue = match.isEmpty ? "目录为空" : "没有匹配项"
        needsLayout = true
    }
    @objc func single() {
        guard tree, table.clickedRow >= 0, rows.indices.contains(table.clickedRow), table.numberOfSelectedRows == 1
        else { return }
        let row = rows[table.clickedRow]
        guard !table.modifyingSelection, row.node.dir else { return }
        if row.open {
            openPaths.remove(row.node.path)
            cache.removeValue(forKey: row.node.path)
        } else {
            openPaths.insert(row.node.path)
        }
        flatten()
    }
    @objc func activate() {
        guard let n = selected.first, let s = store else { return }
        guard !table.modifyingSelection, table.numberOfSelectedRows == 1 else { return }
        if n.dir {
            if tree {
                openPaths.insert(n.path)
                flatten()
            } else {
                navigate(n.path)
            }
        } else {
            onOpen?(n, s)
        }
    }
    override func paint(_ i: Int, _ r: NSRect) {
        guard rows.indices.contains(i) else { return }
        let row = rows[i]
        let n = row.node
        let fade = cutPaths.contains(n.path) ? NSGraphicsContext.current?.cgContext : nil
        fade?.saveGState()
        fade?.setAlpha(0.45)
        defer { fade?.restoreGState() }
        let w = r.width
        let h = r.height
        let root = tree && row.depth == 0
        let active = tree && n.path == openFile && !table.isRowSelected(i)
        if active && w > 12 {
            Ink.select.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 6, dy: 0), xRadius: 4, yRadius: 4).fill()
        }
        let show = showDetails && !root
        let details = ListingDetails(width: w)
        let tight = showDetails && w < 270
        let edge = show ? details.nameEnd : w - 10
        let x = inset(row.depth)
        let arrow = arrowWidth
        if arrow > 0 && n.dir {
            drawIcon(
                row.open ? "chevron.down" : "chevron.right",
                in: .init(x: x, y: (h - 10) / 2, width: 10, height: 10), tint: Ink.dim, weight: .medium)
        }
        let px = x + arrow
        let icon: CGFloat = tight ? 14 : 16
        let sym = n.kind
        drawIcon(
            root ? (store?.remote == true ? "externaldrive.connected.to.line.below" : "folder.fill") : sym.0,
            in: .init(x: px, y: (h - icon) / 2, width: icon, height: icon), tint: root ? Ink.sky : sym.1)
        let nameX = px + icon + space
        let nameEnd = show && (n.dir || n.link) ? details.dateX - 7 : edge
        let txt = n.name + (pending.contains(n.path) ? " …" : "")
        if nameEnd > nameX {
            drawString(
                txt, in: .init(x: nameX, y: 0, width: nameEnd - nameX, height: h),
                font: root ? WorkType.heading : (tight ? WorkType.detail : WorkType.body),
                color: active ? Ink.sky : (n.name.hasPrefix(".") ? Ink.dim : Ink.text), clip: .byTruncatingMiddle)
        }
        if show {
            if !n.dir && !n.link && details.sizeWidth > 0 {
                drawString(
                    details.displaySize(n), in: .init(x: details.sizeX, y: 0, width: details.sizeWidth, height: h),
                    font: details.font, color: Ink.dim, align: .right)
            }
            if details.dateWidth > 0 {
                drawString(
                    details.displayDate(n), in: .init(x: details.dateX, y: 0, width: details.dateWidth, height: h),
                    font: details.font, color: Ink.dim, align: .right)
            }
        }
    }
}
final class JobsGrid: Grid {
    var onSelection: (() -> Void)?
    func tableViewSelectionDidChange(_ notification: Notification) { onSelection?() }
    var items = [Job]()
    var messages: [String]?
    var job: Job? { items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil }
    override var count: Int { messages?.count ?? items.count }
    init() { super.init(color: Ink.surface, rowHeight: 31) }
    required init?(coder: NSCoder) { fatalError() }
    override func paint(_ i: Int, _ r: NSRect) {
        if let m = messages {
            if m.indices.contains(i) {
                drawString(m[i], in: r.insetBy(dx: 12, dy: 0), font: face(12), color: Ink.dim)
            }
            return
        }
        guard items.indices.contains(i) else { return }
        let j = items[i]
        let w = r.width
        let h = r.height
        let tint: C =
            j.state == .failed
            ? Ink.red : (j.state == .done ? Ink.green : (j.state == .paused ? Ink.gold : Ink.sky))
        drawIcon(
            j.upload ? "arrow.up.circle" : "arrow.down.circle",
            in: .init(x: 10, y: (h - 16) / 2, width: 16, height: 16),
            tint: tint)
        drawString(
            j.item.name, in: .init(x: 32, y: 0, width: w * 0.27 - 44, height: h), font: WorkType.body,
            color: Ink.text, clip: .byTruncatingMiddle)
        drawString(
            j.state.rawValue, in: .init(x: w * 0.27, y: 0, width: 54, height: h), font: face(12), color: tint)
        let bar = NSRect(x: w * 0.27 + 60, y: h / 2 - 2, width: w * 0.13, height: 4)
        Ink.hover.setFill()
        bar.fill()
        tint.setFill()
        NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(j.percent), height: 4).fill()
        drawString(
            j.detail.isEmpty ? j.dest : j.detail, in: .init(x: w * 0.4 + 76, y: 0, width: w * 0.6 - 90, height: h),
            font: face(12), color: Ink.dim, clip: .byTruncatingMiddle)
    }
}
