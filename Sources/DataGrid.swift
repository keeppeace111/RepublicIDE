import AppKit

/// A non-painting document tracks the scroll range. Its only drawing child
/// stays the size of the viewport, including for a file with 250,000 rows.
private final class DataExtent: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = nil }
}

final class DataGrid: NSView, NSTextFieldDelegate {
    enum Action {
        case edit(Int, Int, String)
        case add(Int)
        case delete(Int)
        case moveRow(Int, Int)
        case moveColumn(Int, Int)
    }
    private enum Drag {
        case row(Int)
        case column(Int)
        case width(Int, CGFloat)
        case height(Int, CGFloat)
    }
    var edit: ((Action) -> Bool)?
    var onPosition: ((Int, Int) -> Void)?
    weak var history: UndoManager?
    var sheet: DataSheet?
    var header = false
    var inheritedTitles: [String]?
    var allowColumnMoves = true
    func beginPage() {
        heights.removeAll()
        row = 0
        col = 0
        scroll.contentView.scroll(to: .zero)
    }
    private(set) var row = -1, col = 0
    private var widths = [CGFloat]()
    private var heights = [Int: CGFloat]()
    private var xOffsets = [CGFloat](arrayLiteral: 0), yOffsets = [CGFloat](arrayLiteral: 0)
    private let heading: CGFloat = 29, normalHeight: CGFloat = 25
    var firstLine = 1
    var continuous = false
    private var rail: CGFloat {
        let digits = continuous ? max(7, String(firstLine + rows + 1).count) : max(3, String(rows).count)
        return max(49, ceil(CGFloat(digits)*WorkType.figures.pointSize*0.66)+21)
    }
    func displayLine(_ row:Int)->Int {
        guard let sheet else {return firstLine}
        return continuous ? firstLine + sheet.line(row + base) : row + 1
    }
    var contentAnchor: (line:Int,delta:CGFloat) {
        let i = min(max(0,rows-1), max(0,ri(heading)))
        return (displayLine(i),offset.y-y(i))
    }
    var selectedLine: Int {displayLine(max(row,0))}
    var fieldOffset: Int {sheet?.fieldOffset(row+base,col) ?? 0}
    func locate(line:Int, column:Int = 0, byte:Int? = nil, origin:NSPoint? = nil, delta:CGFloat = 0) {
        guard let sheet, rows>0 else { return }
        let r=max(0, min(rows-1, sheet.record(line-firstLine)-base))
        if let origin {
            scroll.contentView.scroll(to:NSPoint(x:origin.x, y:y(r)+delta))
        } else {
            select(r,byte.map{sheet.column(r+base,byte:$0)} ?? column)
            let above = Int(max(0, scroll.contentView.bounds.height-heading)*0.3/normalHeight)
            let at = y(max(0,r-above))
            scroll.contentView.scroll(to:NSPoint(x:offset.x,y:max(0,at)))
        }
    }
    func retainSelection(line:Int,column:Int) {
        guard let sheet, rows>0 else {return}
        let local=sheet.record(line-firstLine)-base
        if (0..<rows).contains(local) && line>=firstLine && displayLine(local)==line {
            select(local,column,reveal:false)
        } else {select(visibleRows.first ?? 0,column,reveal:false)}
    }
    private var drag: Drag?
    private var destination: Int?
    private var dragStart = NSPoint.zero
    private var entry: NSTextField?
    private var editing: (Int, Int)?
    private var committing = false
    private let extent = DataExtent(frame: .zero)
    let scroll = StreamScroll()
    var base: Int { header && (sheet?.rows ?? 0) > 0 ? 1 : 0 }
    var rows: Int { (sheet?.rows ?? 0) - base }
    var columns: Int { sheet?.columns ?? 0 }
    private var offset: NSPoint { scroll.contentView.bounds.origin }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { history }
    private var active = false

    init() {
        super.init(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        scroll.documentView = extent
        extent.addSubview(self)
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewport),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(resized),
            name: NSView.frameDidChangeNotification, object: scroll.contentView)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    // The grid must not retain a scroll view which retains it in turn.
    func detach() {
        cancelEdit()
        removeFromSuperview()
        scroll.documentView = nil
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    func reset(_ data: DataSheet?, header: Bool, fresh: Bool = false) {
        let priorRows = rows
        sheet = data
        self.header = header
        if data == nil {
            xOffsets = [0]
            yOffsets = [0]
            measure()
            return
        }
        if fresh {
            widths.removeAll()
            heights.removeAll()
            row = rows > 0 ? 0 : -1
            col = 0
            scroll.contentView.scroll(to: .zero)
        }
        if widths.count > columns { widths.removeLast(widths.count - columns) }
        for c in widths.count..<columns {
            var width: CGFloat = 106
            if c < 200, let data {
                for i in 0..<min(data.rows, 16) {
                    let s = short(data.value(i, c))
                    width = max(
                        width, ceil((s as NSString).size(withAttributes: [.font: WorkType.body]).width) + 29)
                    if width >= 306 { break }
                }
            }
            widths.append(min(width, 306))
        }
        if priorRows != rows { heights = heights.filter { $0.key < rows } }
        row = max(-1, min(row, rows - 1))
        col = max(0, min(col, columns - 1))
        measure()
    }
    func measuredColumn(_ i: Int) -> CGFloat { widths[i] }
    func measuredRow(_ i: Int) -> CGFloat { heights[i] ?? normalHeight }
    private func measure() {
        xOffsets = [0]
        for w in widths { xOffsets.append(xOffsets.last! + w) }
        yOffsets = [0]
        if !heights.isEmpty {
            yOffsets.reserveCapacity(rows + 1)
            for i in 0..<rows { yOffsets.append(yOffsets.last! + measuredRow(i)) }
        }
        resized()
    }
    private func y(_ n: Int) -> CGFloat { yOffsets.count <= 1 ? CGFloat(n) * normalHeight : yOffsets[n] }
    @objc func resized() {
        if active { return }
        active = true
        let port = scroll.contentView.bounds.size
        extent.setFrameSize(
            NSSize(
                width: max(port.width, rail + (xOffsets.last ?? 0)),
                height: max(port.height, heading + y(rows))))
        active = false
        viewport()
    }
    @objc private func viewport() {
        let region = scroll.contentView.bounds
        if frame != region { frame = region }
        if let (r, c) = editing, let entry, let rect = cellRect(r, c) {
            let section = rect.intersection(r < 0 ? bounds : body)
            if section.width > 20 && section.height > 12 {
                entry.frame = section
            } else if !committing {
                _ = commit()
            }
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }
    private func index(_ value: CGFloat, _ positions: [CGFloat]) -> Int {
        guard value >= 0 else { return -1 }
        var lo = 0
        var hi = positions.count
        while lo < hi {
            let m = (lo + hi) / 2
            if positions[m] <= value { lo = m + 1 } else { hi = m }
        }
        return lo - 1
    }
    private func ri(_ point: CGFloat) -> Int {
        let v = point - heading + offset.y
        if yOffsets.count <= 1 { return Int(floor(v / normalHeight)) }
        return index(v, yOffsets)
    }
    private func ci(_ point: CGFloat) -> Int { index(point - rail + offset.x, xOffsets) }
    private var body: NSRect { NSRect(x: rail, y: heading, width: max(0, W - rail), height: max(0, H - heading)) }
    private var visibleRows: Range<Int> {
        min(rows, max(0, ri(heading)))..<min(rows, max(0, ri(max(H, heading)) + 1))
    }
    private var visibleCols: Range<Int> {
        min(columns, max(0, ci(rail)))..<min(columns, max(0, ci(max(W, rail)) + 1))
    }
    private func cellRect(_ r: Int, _ c: Int) -> NSRect? {
        guard r >= -1 && r < rows && c >= 0 && c < columns else { return nil }
        return NSRect(
            x: rail + xOffsets[c] - offset.x, y: r < 0 ? 0 : heading + y(r) - offset.y,
            width: widths[c], height: r < 0 ? heading : measuredRow(r))
    }
    private func short(_ s: String) -> String {
        let v = s.utf8.count > 512 ? String(s.prefix(180)) + "…" : s
        return v.replacingOccurrences(of: "\r\n", with: "↵ ").replacingOccurrences(of: "\n", with: "↵ ")
            .replacingOccurrences(of: "\r", with: "↵ ")
    }
    private func fill(_ rect: NSRect, _ color: C) {
        color.setFill()
        rect.fill()
    }
    private func line(_ rect: NSRect) {
        fill(NSRect(x: rect.maxX - 1, y: rect.minY, width: 1, height: rect.height), Ink.edge)
    }
    override func draw(_ dirtyRect: NSRect) {
        fill(bounds, Ink.paper)
        guard let data = sheet, let cg = NSGraphicsContext.current?.cgContext else { return }
        let rr = visibleRows
        let cc = visibleCols
        fill(NSRect(x: 0, y: 0, width: rail, height: H), Ink.surface)
        cg.saveGState()
        cg.clip(to: NSRect(x: 0, y: heading, width: W, height: max(0, H - heading)))
        for r in rr {
            let h = measuredRow(r)
            let top = heading + y(r) - offset.y
            let rect = NSRect(x: 0, y: top, width: W, height: h)
            if r == row { fill(rect, Ink.select.withAlphaComponent(0.62)) }
            fill(NSRect(x: 0, y: rect.maxY - 1, width: W, height: 1), Ink.edge)
            drawString(
                "\(displayLine(r))", in: NSRect(x: 0, y: top, width: rail - 11, height: h), font: WorkType.figures,
                color: r == row ? Ink.sky : Ink.faint, align: .right)
        }
        cg.clip(to: body)
        for c in cc {
            let x = rail + xOffsets[c] - offset.x
            let w = widths[c]
            line(NSRect(x: x, y: heading, width: w, height: H))
            for r in rr {
                let rect = NSRect(x: x, y: heading + y(r) - offset.y, width: w, height: measuredRow(r))
                if r == row && c == col {
                    fill(rect, Ink.select)
                    Ink.blue.setStroke()
                    NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
                }
                let text = short(data.value(r + base, c))
                let numeric = Double(text) != nil
                drawString(
                    text, in: rect.insetBy(dx: 10, dy: 0), font: WorkType.body, color: Ink.text,
                    align: numeric ? .right : .left)
            }
        }
        cg.restoreGState()
        let top = NSRect(x: 0, y: 0, width: W, height: heading)
        fill(top, Ink.frame)
        drawString(
            "#", in: NSRect(x: 0, y: 0, width: rail - 11, height: heading), font: WorkType.figures, color: Ink.dim,
            align: .right)
        cg.saveGState()
        cg.clip(to: NSRect(x: rail, y: 0, width: max(0, W - rail), height: heading))
        for c in cc {
            let rect = cellRect(-1, c)!
            if c == col && row >= 0 { fill(rect, Ink.select) }
            let field =
                base == 1
                ? short(data.value(0, c))
                : (inheritedTitles.flatMap { $0.indices.contains(c) ? short($0[c]) : nil } ?? "")
            drawString(
                field.isEmpty ? "列 \(c+1)" : field, in: rect.insetBy(dx: 10, dy: 0), font: WorkType.heading,
                color: c == col ? Ink.sky : Ink.text)
            line(rect)
        }
        cg.restoreGState()
        fill(NSRect(x: 0, y: heading - 1, width: W, height: 1), Ink.edge)
        line(NSRect(x: 0, y: 0, width: rail, height: H))
        if let destination {
            switch drag {
            case .column(let c):
                let x = rail + xOffsets[destination + (destination > c ? 1 : 0)] - offset.x
                fill(NSRect(x: x - 1, y: 0, width: 2, height: H), Ink.blue)
            case .row(let r):
                let y = heading + self.y(destination + (destination > r ? 1 : 0)) - offset.y
                fill(NSRect(x: 0, y: y - 1, width: W, height: 2), Ink.blue)
            default: break
            }
        }
    }
    func select(_ r: Int, _ c: Int, reveal: Bool = true) {
        row = rows == 0 ? -1 : max(0, min(r, rows - 1))
        col = max(0, min(c, columns - 1))
        if reveal, let rect = cellRect(row, col), !body.isEmpty {
            var p = offset
            if rect.maxX > W { p.x += rect.maxX - W }
            if rect.minX < rail { p.x = xOffsets[col] }
            if rect.maxY > H { p.y += rect.maxY - H }
            if rect.minY < heading && row >= 0 { p.y = self.y(row) }
            scroll.contentView.scroll(to: p)
        }
        needsDisplay = true
        onPosition?(displayLine(max(row,0)), col + 1)
    }
    func focus() { window?.makeFirstResponder(self) }
    func addRow() { if commit() { _ = edit?(.add(row + 1)) } }
    func deleteRow() { if commit() && row >= 0 { _ = edit?(.delete(row)) } }
    var mayEdit: (() -> Bool)?
    func beginEdit(_ r: Int, _ c: Int) {
        guard mayEdit?() != false, commit(), let sheet, r + base >= 0, let rect = cellRect(r, c) else { return }
        let s = sheet.value(r + base, c)
        if s.contains("\n") || s.contains("\r") || s.contains("\r\n") {
            _ = ask("多行内容", "请切换到文本视图，保留单元格中的换行。")
            return
        }
        if r >= 0 { select(r, c) }
        let field = NSTextField(string: s)
        field.isBordered = true
        field.bezelStyle = .squareBezel
        field.font = WorkType.body
        field.backgroundColor = Ink.paper
        field.textColor = Ink.text
        field.isAutomaticTextCompletionEnabled = false
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.frame = (cellRect(r, c) ?? rect).intersection(r < 0 ? bounds : body)
        editing = (r, c)
        entry = field
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        if let text = field.currentEditor() as? NSTextView {
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.isAutomaticSpellingCorrectionEnabled = false
            text.isAutomaticTextReplacementEnabled = false
        }
    }
    private func cancelEdit() {
        let field = entry
        entry = nil
        editing = nil
        field?.delegate = nil
        field?.abortEditing()
        field?.removeFromSuperview()
    }
    @discardableResult func commit() -> Bool {
        guard !committing, let (r, c) = editing, let entry else { return true }
        committing = true
        let value = (entry.currentEditor() as? NSTextView)?.string ?? entry.stringValue
        let ok = edit?(.edit(r, c, value)) ?? false
        if ok { cancelEdit() }
        committing = false
        return ok
    }
    func controlTextDidEndEditing(_ obj: Notification) { _ = commit() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)):
            cancelEdit()
            focus()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
            #selector(NSResponder.insertBacktab(_:)):
            if commit() {
                focus()
                if command == #selector(NSResponder.insertNewline(_:)) {
                    select(row + 1, col)
                } else {
                    select(row, col + (command == #selector(NSResponder.insertTab(_:)) ? 1 : -1))
                }
            }
        default: return false
        }
        return true
    }
    override func resetCursorRects() {
        guard sheet != nil else { return }
        let top = NSRect(x: rail, y: 0, width: max(0, W - rail), height: heading)
        addCursorRect(top, cursor: .openHand)
        addCursorRect(NSRect(x: 0, y: heading, width: rail, height: max(0, H - heading)), cursor: .openHand)
        for c in visibleCols {
            addCursorRect(
                NSRect(x: rail + xOffsets[c + 1] - offset.x - 4, y: 0, width: 8, height: heading),
                cursor: .resizeLeftRight)
        }
        for r in visibleRows {
            addCursorRect(
                NSRect(x: 0, y: heading + y(r + 1) - offset.y - 4, width: rail, height: 8), cursor: .resizeUpDown)
        }
    }
    override func mouseDown(with e: NSEvent) {
        guard commit(), sheet != nil else { return }
        focus()
        drag = nil
        destination = nil
        let p = convert(e.locationInWindow, from: nil)
        dragStart = p
        let r = ri(p.y)
        let c = ci(p.x)
        if p.y < heading && p.x >= rail {
            if let i = visibleCols.first(where: { abs(rail + xOffsets[$0 + 1] - offset.x - p.x) <= 4 }) {
                drag = .width(i, widths[i])
                return
            }
            guard c >= 0 && c < columns else { return }
            if e.clickCount >= 2 && base == 1 {
                beginEdit(-1, c)
                return
            }
            select(row, c, reveal: false)
            if allowColumnMoves { drag = .column(c) }
        } else if p.y >= heading && p.x < rail {
            if let i = visibleRows.first(where: { abs(heading + y($0 + 1) - offset.y - p.y) <= 4 }) {
                drag = .height(i, measuredRow(i))
                return
            }
            guard r >= 0 && r < rows else { return }
            select(r, col, reveal: false)
            drag = .row(r)
        } else if p.y >= heading && p.x >= rail && r < rows && c < columns && r >= 0 && c >= 0 {
            select(r, c, reveal: false)
            if e.clickCount >= 2 { beginEdit(r, c) }
        }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let drag else { return }
        let p = convert(e.locationInWindow, from: nil)
        let dx = p.x - dragStart.x
        let dy = p.y - dragStart.y
        switch drag {
        case .width(let c, let w):
            widths[c] = min(4096, max(52, w + dx))
            measure()
        case .height(let r, let h):
            heights[r] = min(360, max(21, h + dy))
            measure()
        case .row:
            if abs(dy) > 3 {
                if p.y > H - 9 || p.y < heading + 9 {
                    scroll.contentView.scroll(to: NSPoint(x: offset.x, y: offset.y + (p.y > H - 9 ? 18 : -18)))
                }
                destination = max(0, min(rows - 1, ri(p.y)))
            }
        case .column:
            if abs(dx) > 3 {
                if p.x > W - 9 || p.x < rail + 9 {
                    scroll.contentView.scroll(to: NSPoint(x: offset.x + (p.x > W - 9 ? 18 : -18), y: offset.y))
                }
                destination = max(0, min(columns - 1, ci(p.x)))
            }
        }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        let old = drag
        let target = destination
        drag = nil
        destination = nil
        needsDisplay = true
        guard let target else { return }
        switch old {
        case .row(let from) where from != target:
            if edit?(.moveRow(from, target)) == true {
                var moved = [Int: CGFloat]()
                for (index, h) in heights {
                    let j =
                        index == from
                        ? target
                        : from < index && index <= target
                            ? index - 1 : target <= index && index < from ? index + 1 : index
                    moved[j] = h
                }
                heights = moved
                measure()
            }
        case .column(let from) where from != target:
            if edit?(.moveColumn(from, target)) == true, from < widths.count, target < widths.count {
                widths.insert(widths.remove(at: from), at: target)
                measure()
            }
        default: break
        }
    }
    override func keyDown(with e: NSEvent) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch e.keyCode {
        case 123: select(row, col - 1)
        case 124: select(row, col + 1)
        case 125: select(row + 1, col)
        case 126: select(row - 1, col)
        case 36, 76: if row >= 0 { beginEdit(row, col) }
        case 48: select(row, col + (flags.contains(.shift) ? -1 : 1))
        case 51, 117: if row >= 0 { _ = edit?(.edit(row, col, "")) }
        default: super.keyDown(with: e)
        }
    }
    @objc func copy(_ sender: Any?) { if row >= 0, let data = sheet { copyValue(data.value(row + base, col)) } }
    @objc func paste(_ sender: Any?) {
        if row >= 0, let text = NSPasteboard.general.string(forType: .string) { _ = edit?(.edit(row, col, text)) }
    }
    @objc func cut(_ sender: Any?) {
        if row >= 0 {
            copy(sender)
            _ = edit?(.edit(row, col, ""))
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard commit() else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let r = ri(p.y)
        let c = ci(p.x)
        if p.y >= heading && r < rows { select(r, p.x < rail ? col : c, reveal: false) }
        let m = workMenu()
        if row >= 0 {
            m.option("编辑单元格") { self.beginEdit(self.row, self.col) }
            m.option("复制单元格") { self.copy(nil) }
            m.option("在上方插入行") { _ = self.edit?(.add(self.row)) }
        }
        m.option("添加行") { self.addRow() }
        if row >= 0 { m.option("删除当前行") { self.deleteRow() } }
        return m
    }
}
