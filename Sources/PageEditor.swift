import AppKit

/// The native horizontal scrollbar belongs to each editor. Vertical movement
/// uses the same clip view, but the thumb to its right represents the full file.
final class StreamScroll: NSScrollView {
    var beyond: ((CGFloat) -> Void)?
    override func scrollWheel(with event: NSEvent) {
        if beyond == nil || abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            || event.modifierFlags.contains(.shift)
        {
            super.scrollWheel(with: event)
            return
        }
        moveVertically(-event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 27))
    }
    func moveVertically(_ amount: CGFloat) {
        var box = contentView.bounds
        box.origin.y += amount
        let clamped = contentView.constrainBoundsRect(box)
        contentView.scroll(to: clamped.origin)
        reflectScrolledClipView(contentView)
        let excess = box.minY - clamped.minY
        if abs(excess) > 0.5 { beyond?(excess) }
    }
}

final class FileRail: NSView {
    var seek: ((Double) -> Void)?
    var wheel: ((NSEvent) -> Void)?
    var preview: ((Double) -> Void)?
    private var fraction = 0.0
    private var hold: CGFloat?
    private var drag: Double?
    private var height: CGFloat { min(30, H) }
    private var travel: CGFloat { max(1, H - height) }
    override var isFlipped: Bool { true }
    func show(_ value: Double) {
        fraction = min(1, max(0, value))
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        Ink.surface.setFill()
        bounds.fill()
        let y = travel * CGFloat(drag ?? fraction)
        (drag == nil ? Ink.dim.withAlphaComponent(0.52) : Ink.sky).setFill()
        NSBezierPath(roundedRect: NSRect(x: 2, y: y, width: max(0, W - 4), height: height), xRadius: 4, yRadius: 4)
            .fill()
    }
    private func update(_ event: NSEvent) {
        let pos = convert(event.locationInWindow, from: nil).y
        let value = max(0, min(1, Double((pos - (hold ?? height / 2)) / travel)))
        drag = value
        preview?(value)
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        let offset = convert(event.locationInWindow, from: nil).y - travel * fraction
        hold = (0...height).contains(offset) ? offset : height / 2
        update(event)
    }
    override func mouseDragged(with event: NSEvent) { update(event) }
    override func mouseUp(with event: NSEvent) {
        update(event)
        hold = nil
        if let value = drag {
            drag = nil
            seek?(value)
        }
        needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) { wheel?(event) }
}

/// The active 2–3 blocks overlap their neighbours. Anchors are physical file
/// lines plus a pixel remainder, not percentages of the recycled NSTextView.
final class PageEditor: Deck {
    let file: PagedFile
    weak var buffer: Buffer?
    private(set) var page: PagedFile.Page
    private(set) var count: Int
    private var size: Int64
    private var total: Int?
    private var indexStatus = ""
    private let body: NSView
    private let bar = Deck(Ink.surface)
    private let border = Deck(Ink.edge)
    private let progressLine = Deck(Ink.blue)
    let rail = FileRail()
    let input = NSTextField()
    let query = NSSearchField()
    let back = Tool("chevron.up", "", "上一个匹配   ⇧⌘G")
    let forward = Tool("chevron.down", "", "下一个匹配   ⌘G")
    let jumpButton = Tool("arrow.turn.down.right", "", "跳转到行   ⌘L")
    private let detail = label("", 12, Ink.dim)
    private let state = label("", 12, Ink.sky)
    let cancel = Tool("xmark.circle", "取消", "取消操作", Ink.red)
    private let lockout = Deck(Ink.frame.withAlphaComponent(0.13))
    private var task: BlockOperation?
    private var labelText = ""
    private var fraction = 0.0
    private var scrolling = false
    private var applying = false
    private var observedY: CGFloat = 0
    private var observing: ObjectIdentifier?
    private var waiting = false
    private var overshoot: CGFloat = 0
    private var previousResult: (term: String, match: NSRange, line: Int, col: Int)?
    private var originalSearch: String?
    // Native text undo owns its document's ranges. Keep only the last edit
    // when that document is recycled, and reload its window before restoring.
    struct UndoPoint {
        let index: Int
        let line: Int
        let column: Int
        let text: String
    }
    private var pendingText: String?
    private var priorText: String?
    private var checkpoint: UndoPoint?
    func edited(_ text: String) {
        guard !applying else { return }
        priorText = pendingText ?? page.text
        pendingText = text
    }
    private func registerCheckpoint() {
        guard let history = buffer?.editor.sharedHistory, let point = checkpoint else { return }
        history.registerUndo(withTarget: self) { pager in
            guard !pager.busy, pager.checkpoint != nil else { return }
            pager.run?(.restore(point))
        }
        history.setActionName("上一次编辑")
    }
    private var suppressNavigation = false
    func changeView(_ body: () -> Void) {
        suppressNavigation = true
        body()
        suppressNavigation = false
        updatePosition()
    }
    var run: ((Tabs.PageOperation) -> Void)?
    var busy: Bool { task != nil }
    private var grid: DataGrid? { buffer?.dataPane?.dataMode == true ? buffer?.dataPane?.grid : nil }
    private var scroll: StreamScroll? { grid?.scroll ?? buffer?.editor.scroll }
    private var top: (line: Int, delta: CGFloat) {
        grid?.contentAnchor ?? buffer?.editor.contentAnchor ?? (page.firstLine, 0)
    }
    var visibleLine: Int { top.line }

    init(_ file: PagedFile, page: PagedFile.Page, buffer: Buffer) {
        self.file = file
        self.page = page
        self.buffer = buffer
        self.count = file.count
        self.size = file.size
        self.total = file.totalLines
        body = buffer.dataPane ?? buffer.editor as NSView
        super.init(Ink.paper)
        add(body, rail, lockout, bar)
        bar.add(query, back, forward, input, jumpButton, detail, state, cancel, border, progressLine)
        query.placeholderString = "全文查找"
        query.toolTip = "查找整份文件，包括未保存的内容   ⌘F"
        query.sendsSearchStringImmediately = false
        query.sendsWholeSearchString = true
        input.placeholderString = "跳转到行"
        input.toolTip = "输入整份文件的行号并回车   ⌘L"
        query.target = self
        query.action = #selector(submitSearch)
        input.target = self
        input.action = #selector(submit)
        for field in [input, query] {
            field.font = WorkType.body
            field.textColor = Ink.text
            field.focusRingType = .none
            field.backgroundColor = Ink.paper
            field.bezelStyle = .roundedBezel
        }
        query.setAccessibilityLabel("全文查找")
        input.setAccessibilityLabel("跳转到行")
        cancel.actionBlock = { [weak self] in
            self?.task?.cancel()
            self?.state.stringValue = "正在取消…"
            self?.cancel.isEnabled = false
        }
        back.actionBlock = { [weak self] in self?.findNext(true) }
        forward.actionBlock = { [weak self] in self?.findNext(false) }
        jumpButton.actionBlock = { [weak self] in self?.submit() }
        for button in [back, forward, jumpButton, cancel] { button.iconSize = 13 }
        rail.seek = { [weak self] value in self?.seek(value) }
        rail.wheel = { [weak self] event in self?.scroll?.scrollWheel(with: event) }
        rail.preview = { [weak self] value in
            guard let self, !self.busy else { return }
            self.detail.stringValue = String(
                format: "%.1f%%    ·    %@", 100 * value, formatBytes(Int64(Double(self.size) * value)))
        }
        rail.toolTip = "拖动定位到文件任意位置"
        buffer.editor.stream = self
        buffer.editor.firstLine = page.firstLine
        buffer.editor.continues = page.end < size
        for s in [buffer.editor.scroll, buffer.dataPane?.grid.scroll].compactMap({ $0 }) {
            s.hasVerticalScroller = false
            s.verticalScrollElasticity = .none
            s.beyond = { [weak self, weak s] delta in
                guard let self, self.scroll === s else { return }
                self.reachedEdge(delta)
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(viewport(_:)), name: NSView.boundsDidChangeNotification,
                object: s.contentView)
        }
        redraw()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func redraw() {
        let show = busy && !scrolling
        state.isHidden = !show
        lockout.isHidden = !show
        progressLine.isHidden = !show
        cancel.isHidden = !show
        detail.isHidden = show
        for v in [query, input, back, forward, jumpButton] as [NSControl] {
            v.isEnabled = !busy
            v.isHidden = show
        }
        needsLayout = true
    }
    func findText() {
        guard !busy else { return }
        let chosen = buffer?.editor.selectedText ?? ""
        if grid == nil && !chosen.isEmpty && chosen.utf16.count <= 512 { query.stringValue = chosen }
        window?.makeFirstResponder(query)
        query.selectText(nil)
    }
    func goToLine() {
        guard !busy else { return }
        input.stringValue = String(grid?.selectedLine ?? buffer?.editor.selectedLine ?? page.firstLine)
        window?.makeFirstResponder(input)
        input.selectText(nil)
    }
    func jump(_ line: Int) {
        guard line > 0, !busy else { return }
        previousResult = nil
        run?(.jump(line))
    }
    @objc func submit() {
        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(raw), n > 0 else {
            goToLine()
            return
        }
        jump(n)
    }
    @objc func submitSearch() {
        guard !query.stringValue.isEmpty else {
            previousResult = nil
            updatePosition()
            return
        }
        findNext(NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
    }
    func findNext(_ backwards: Bool) {
        guard !busy, let b = buffer, b.finishCell() else { return }
        let term = query.stringValue
        guard !term.isEmpty else {
            findText()
            return
        }
        let offset: Int
        if let grid {
            if let hit = previousResult, hit.term == term, hit.line == grid.selectedLine, hit.col == grid.col,
                originalSearch?.utf8.elementsEqual(b.editor.text.utf8) == true
            {
                offset = backwards ? hit.match.location : NSMaxRange(hit.match)
            } else {
                let bytes = b.editor.text.utf8
                offset = String(decoding: bytes.prefix(grid.fieldOffset), as: UTF8.self).utf16.count
            }
        } else {
            let range = b.editor.selectedRange
            offset = backwards ? range.location : NSMaxRange(range)
        }
        run?(.search(term, offset, backwards))
    }
    func seek(_ value: Double) {
        guard !busy else { return }
        let value = max(0, min(value, 1))
        run?(.seek(min(count - 1, Int(Double(count) * value)), value))
    }
    @objc private func viewport(_ note: Notification) {
        guard let scroll, let clip = note.object as? NSClipView, clip === scroll.contentView, !applying,
            !suppressNavigation,
            window != nil, !body.isHiddenOrHasHiddenAncestor, clip.bounds.height > 4
        else { return }
        let current = clip.bounds.minY
        let id = ObjectIdentifier(clip)
        let change = observing == id ? current - observedY : 0
        observing = id
        observedY = current
        guard !busy else { return }
        updatePosition()
        let available = (scroll.documentView?.bounds.height ?? 0) - clip.bounds.height
        let margin = max(0, min(available * 0.15, clip.bounds.height * 1.6))
        guard available > 0, abs(change) > 0.1 else { return }
        if change > 0 && current >= available - margin { advance(1) }
        if change < 0 && current <= margin { advance(-1) }
    }
    private func reachedEdge(_ dy: CGFloat) {
        guard !applying, !busy || scrolling else { return }
        let can = dy > 0 ? page.end < size : page.start > 3
        guard can else { return }
        overshoot = max(-1500, min(1500, overshoot + dy))
        advance(dy > 0 ? 1 : -1)
    }
    private func advance(_ direction: Int) {
        guard !waiting, !busy, let b = buffer, !b.editor.isComposing,
            direction > 0 ? page.end < size : page.start > 3
        else { return }
        waiting = true
        let index = page.index
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.waiting = false
            guard !self.busy, self.page.index == index, self.window != nil else { return }
            self.run?(.scroll(index + direction))
        }
    }
    func updatePosition() {
        guard !busy, !applying, let scroll else { return }
        let view = scroll.contentView.bounds
        let available = max(1, (scroll.documentView?.bounds.height ?? 0) - view.height)
        let local = max(0, min(1, view.minY / available))
        let position = Double(page.start) + Double(page.end - page.start) * Double(local)
        let ratio = min(1, max(0, position / Double(max(1, size))))
        rail.show(ratio)
        let first = max(1, top.line)
        let suffix = page.fragment ? "    ·    长行文本" : ""
        let prefix = total.map { "第 \(first) 行 / \($0) 行" } ?? "第 \(first) 行"
        let info = indexStatus.isEmpty ? "" : "    ·    " + indexStatus
        detail.stringValue = prefix + info + "    ·    " + formatBytes(size) + suffix
        detail.toolTip = detail.stringValue + String(format: "    ·    %.2f%%", ratio * 100)
    }
    func start(_ message: String, auto: Bool, token: BlockOperation) {
        task = token
        scrolling = auto
        labelText = message
        fraction = 0
        cancel.isEnabled = true
        state.stringValue = message
        if auto { detail.stringValue = "正在加载…" }
        redraw()
    }
    func prepareCommit(_ token: BlockOperation) -> Bool {
        guard task === token, !token.isCancelled else { return false }
        cancel.isEnabled = false
        state.stringValue = "正在提交修改并更新索引…"
        return true
    }
    func progress(_ token: BlockOperation, done: Int64, total: Int64) {
        guard task === token, !token.isCancelled else { return }
        fraction = min(1, Double(done) / Double(max(1, total)))
        state.stringValue = labelText + "     " + formatBytes(done) + " / " + formatBytes(total)
        needsLayout = true
    }
    func finish(_ result: PagedFile.Page?, action: Tabs.PageOperation) {
        guard let b = buffer else { return }
        let old = page
        applying = true
        let anchor = top
        let xy = scroll?.contentView.bounds.origin ?? .zero
        let selected = grid?.selectedLine ?? b.editor.selectedLine
        let column = grid?.col ?? 0
        let sel = b.editor.selectedRange
        let caretColumn = sel.location - b.editor.offsetForLine(b.editor.selectedLine)
        task = nil
        scrolling = false
        count = file.count
        size = file.size
        total = file.totalLines
        indexStatus = file.indexStatus
        if case .save = action, let receipt = file.savedDelta, receipt.inplace {
            indexStatus = "原位写入 \(receipt.written) 字节" + (indexStatus.isEmpty ? "" : "    ·    " + indexStatus)
        }
        defer {
            applying = false
            overshoot = 0
            observedY = scroll?.contentView.bounds.minY ?? 0
            observing = scroll.map { ObjectIdentifier($0.contentView) }
            redraw()
            updatePosition()
            if case .search = action, result == nil { detail.stringValue = "全文未找到匹配项" }
        }
        guard let result else {
            if case .restore = action { registerCheckpoint() }
            return
        }
        let restoring: UndoPoint?
        switch action {
        case .restore(let point):
            restoring = point
            checkpoint = nil
        case .save:
            b.editor.sharedHistory.removeAllActions(withTarget: self)
            checkpoint = nil
            restoring = nil
        default:
            restoring = nil
            if !b.dirty {
                checkpoint = nil
            } else if let priorText, let pendingText, !pendingText.utf8.elementsEqual(old.text.utf8) {
                checkpoint = UndoPoint(index: old.index, line: selected, column: column, text: priorText)
            }
        }
        pendingText = nil
        priorText = nil
        page = result
        b.editor.firstLine = result.firstLine
        b.editor.continues = result.end < size
        let displayed = restoring?.text ?? result.text
        if !b.editor.text.utf8.elementsEqual(displayed.utf8) || old.start != result.start {
            b.editor.text = displayed
            registerCheckpoint()
        }
        b.dataPane?.bindPage(result, first: file.firstText)
        b.content.layoutSubtreeIfNeeded()
        let text = b.editor
        func reveal(_ line: Int, _ range: NSRange) {
            if let g = grid, line >= result.firstLine + g.base, g.rows > 0 {
                let raw = text.text as NSString
                let n = raw.substring(to: min(range.location, raw.length)).utf8.count
                g.locate(line: line, byte: n)
            } else {
                _ = b.dataPane?.showText(focus: false)
                b.content.layoutSubtreeIfNeeded()
                text.reveal(range)
            }
        }
        switch action {
        case .restore(let point):
            if let g = grid {
                g.locate(line: point.line, column: point.column)
            } else {
                text.reveal(NSRange(location: text.offsetForLine(point.line), length: 0))
            }
        case .jump, .search:
            let range = result.match ?? NSRange(location: result.focusOffset, length: 0)
            reveal(result.targetLine, range)
            if case .search(let term, _, _) = action {
                previousResult = (term, range, result.targetLine, grid?.col ?? 0)
                originalSearch = grid != nil ? b.editor.text : nil
            }
            input.stringValue = ""
        case .seek(_, let ratio):
            if ratio == 0 || ratio == 1 {
                let last = ratio == 1
                if let g = grid {
                    g.select(last ? g.rows - 1 : 0, 0)
                } else {
                    text.reveal(NSRange(location: last ? text.text.utf16.count : 0, length: 0))
                }
                let clip = scroll?.contentView
                let maxY =
                    last ? max(0, (scroll?.documentView?.bounds.height ?? 0) - (clip?.bounds.height ?? 0)) : 0
                clip?.scroll(to: NSPoint(x: 0, y: maxY))
            } else {
                let fileByte = Int64(Double(size) * ratio)
                let f = max(0, min(1, Double(fileByte - result.start) / Double(max(1, result.end - result.start))))
                let guess = Int(Double(result.text.utf16.count) * f)
                let line = text.lineAtOffset(guess)
                reveal(
                    line,
                    NSRange(location: result.fragment ? result.focusOffset : text.offsetForLine(line), length: 0))
            }
        case .scroll, .save, .copy:
            if let g = grid {
                g.locate(line: anchor.line, origin: xy, delta: anchor.delta + overshoot)
                g.retainSelection(line: selected, column: column)
            } else if result.fragment && result.lineCount <= 2 {
                text.reveal(NSRange(location: result.focusOffset, length: 0))
            } else {
                let visible = selected >= result.firstLine && selected < result.firstLine + result.lineCount
                let location =
                    text.offsetForLine(visible ? selected : anchor.line) + (visible ? max(0, caretColumn) : 0)
                text.placeAnchor(
                    line: anchor.line, delta: anchor.delta + overshoot, origin: xy,
                    selection: NSRange(location: location, length: visible ? sel.length : 0))
            }
        }
    }
    override func layout() {
        super.layout()
        let h: CGFloat = 36
        let w: CGFloat = 12
        bar.place(0, 0, W, h)
        body.place(0, h, W - w, H - h)
        lockout.frame = body.frame
        rail.place(W - w, h, w, H - h)
        border.place(0, h - 1, W, 1)
        progressLine.place(0, h - 2, max(2, CGFloat(fraction) * W), 2)
        let narrow = W < 410
        let field = max(60, min(235, W * (narrow ? 0.34 : 0.32)))
        let x = field + 67
        query.place(7, 6, field, 24)
        back.place(field + 10, 5, 25, 26)
        forward.place(field + 36, 5, 25, 26)
        let target = max(54, min(110, W - x - 39))
        input.place(x, 6, target, 24)
        jumpButton.place(x + target + 2, 5, 25, 26)
        cancel.place(W - 72, 4, 65, 28)
        state.place(13, 8, W - 90, 20)
        detail.place(x + target + 43, 8, W - x - target - 46, 20)
        detail.isHidden = (busy && !scrolling) || W - x - target < 115
        if !busy && !applying && observing == nil, let scroll {
            observing = ObjectIdentifier(scroll.contentView)
            observedY = scroll.contentView.bounds.minY
            updatePosition()
        }
    }
}

extension Tabs {
    enum PageOperation {
        case scroll(Int)
        case seek(Int, Double)
        case search(String, Int, Bool)
        case jump(Int)
        case restore(PageEditor.UndoPoint)
        case save(Bool)
        case copy(URL)
    }
    func processPage(_ b: Buffer, action: PageOperation) {
        guard let pager = b.pager, !b.saving, b.finishCell() else { return }
        guard fileBusy?(b.store) != true else {
            status?("请等待文件操作完成")
            return
        }
        let file = pager.file
        let page = pager.page
        let token = BlockOperation()
        let auto: Bool
        let message: String
        let node = b.store.remote && file.indexStatus != "本地分块扫描"
        switch action {
        case .scroll:
            auto = true
            message = "正在读取"
        case .seek:
            auto = false
            message = node ? "服务器正在定位行号" : "正在定位并统计行号"
        case .jump(let line):
            auto = false
            message = (node ? "服务器" : "") + "正在定位第 \(line) 行"
        case .restore:
            auto = false
            message = "正在撤销"
        case .search:
            auto = false
            message = node ? "服务器正在查找全文" : "正在查找全文"
        case .save where b.store.remote:
            auto = false
            message = "正在提交增量并校验远程文件"
        default:
            auto = false
            message = "正在保存"
        }
        if b === current && !auto { window?.makeFirstResponder(nil) }
        let text = b.editor.text
        b.saving = true
        b.editor.isReadOnly = true
        needsLayout = true
        pager.start(message, auto: auto, token: token)
        b.store.load({ _ -> PagedFile.Page? in
            func cancelled() -> Bool { token.isCancelled }
            guard !cancelled() else { throw KError("已取消") }
            try file.stage(page, text: text)
            guard !cancelled() else { throw KError("已取消") }
            var lastUpdate = Date.distantPast
            func report(_ done: Int64, _ total: Int64) {
                if Date().timeIntervalSince(lastUpdate) < 0.12 && done < total { return }
                lastUpdate = Date()
                kdAsync { [weak pager] in pager?.progress(token, done: done, total: total) }
            }
            let value: PagedFile.Page?
            switch action {
            case .seek(let index, _), .scroll(let index):
                value = try file.window(index, cancelled: cancelled, progress: report)
            case .jump(let n):
                value = try file.jump(line: n, cancelled: cancelled, progress: report)
            case .search(let term, let offset, let back):
                value = try file.search(
                    term, from: page, offset: offset, backwards: back, cancelled: cancelled, progress: report)
            case .restore(let point):
                let target = try file.window(point.index, cancelled: cancelled, progress: report)
                guard !cancelled() else { throw KError("已取消") }
                try file.stage(target, text: point.text)
                // Once staged, show the restored text even if the server goes
                // offline during the final refresh. Never discard a local edit.
                return (try? file.window(point.index)) ?? target
            case .copy(let url):
                try file.saveCopy(to: url, cancelled: cancelled, progress: report)
                return nil
            case .save:
                file.beginCommit = { [weak pager] in
                    DispatchQueue.main.sync { pager?.prepareCommit(token) ?? false }
                }
                defer { file.beginCommit = nil }
                try file.save(cancelled: cancelled, progress: report)
                return try? file.window(max(0, min(file.count - 1, page.index)))
            }
            guard !cancelled() else { throw KError("已取消") }
            return value
        }) { [weak self] result in
            guard let self else { return }
            b.saving = false
            b.editor.isReadOnly = false
            defer {
                b.sync()
                self.needsLayout = true
                self.changed?()
                if self.current === b && self.previewVisible && !auto { b.focus() }
            }
            do {
                let updated = try result.get()
                b.dirty = file.dirty
                pager.finish(updated, action: action)
                switch action {
                case .save(let closeAfter):
                    self.saved?(b.store, b.path)
                    if !closeAfter && updated == nil {
                        self.close(b, force: true)
                        self.error?("文件已保存，重新载入失败。请重新打开文件。")
                    } else {
                        self.status?("已保存 " + (file.savedDelta.map { $0.summary + "    ·    " } ?? "") + b.title)
                        if closeAfter { self.close(b, force: true) }
                    }
                case .copy(let url): self.status?("已保存完整副本  " + url.path)
                case .search:
                    let hint = file.indexStatus.isEmpty ? "" : "    ·    " + file.indexStatus
                    if let updated {
                        self.status?("全文匹配  ·  第 \(updated.targetLine) 行" + hint)
                    } else {
                        self.status?("全文未找到匹配项" + hint)
                    }
                default: break
                }
            } catch {
                pager.finish(nil, action: action)
                if token.isCancelled {
                    self.status?("已取消，编辑内容已保留")
                } else {
                    self.error?(error.localizedDescription)
                }
            }
        }
    }
}
