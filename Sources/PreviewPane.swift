import AppKit
import PDFKit

final class PreviewPane: Deck {
    static let extensions: Set<String> = [
        "pdf", "svg", "png", "jpg", "jpeg", "webp", "bmp", "gif", "tif", "tiff", "heic", "heif", "avif"
    ]
    static func supports(_ path: String) -> Bool { extensions.contains(Node(path).ext) }
    // Never decode a stack of inactive tabs concurrently.
    private static let decode: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    let store: Store
    private(set) var path: String
    private let format: String
    private var source = PreviewSource()
    private(set) var file: URL?
    private var visible = false, disposed = false
    private var decoding: Operation?, finding: Operation?
    private var isPDF: Bool { format == "pdf" }
    private(set) var pdf: PDFDocument?
    private(set) var pageIndex = 0
    private var pageTurns = [Int: Int]()
    private var scale: CGFloat = 1
    private(set) var fitting = true
    private var lastMatch: (page: Int, range: NSRange)?
    private var lastQuery = ""
    private(set) var problem: String?
    var ready: Bool { canvas.page != nil || canvas.image != nil }
    let scroll = NSScrollView(), canvas = PreviewCanvas(), extent = PreviewExtent()
    private let buttons = Deck(Ink.surface), searchBar = Deck(Ink.frame)
    private let previous = Tool("chevron.left", "", "上一页"), next = Tool("chevron.right", "", "下一页")
    private let pages = Tool("", "", "跳转到页…", Ink.text), dimensions = label("", 12, Ink.dim)
    private let smaller = Tool("minus", "", "缩小  ⌘−"), larger = Tool("plus", "", "放大  ⌘+")
    private let percent = Tool("", "", "原始大小", Ink.text), fit = Tool("arrow.up.left.and.down.right.magnifyingglass", "", "适应窗口")
    private let turn = Tool("rotate.right", "", "顺时针旋转 90°")
    private let background = Tool("circle.lefthalf.filled", "", "切换图片背景")
    private let reload = Tool("arrow.clockwise", "", "重新读取原文件"), more = Tool("ellipsis", "", "预览选项")
    private let fullscreen = Tool("arrow.up.left.and.arrow.down.right", "", "全屏预览  ·  Esc 退出")
    private let find = Tool("magnifyingglass", "", "搜索 PDF 文字  ⌘F")
    let query = NSSearchField()
    private let matchStatus = label("", 12, Ink.dim)
    private let back = Tool("chevron.up", "", "上一个匹配项"), forward = Tool("chevron.down", "", "下一个匹配项")
    private let dismiss = Tool("xmark", "", "关闭搜索")
    private let empty = label("", 13, Ink.dim), retry = Tool("arrow.clockwise", "重新载入", "重新载入", Ink.sky)
    private let border = Deck(Ink.edge)
    init(path: String, store: Store) {
        self.store = store
        self.path = path
        format = Node(path).ext
        super.init(Ink.paper)
        add(empty, retry, scroll, buttons, searchBar, border)
        buttons.add(previous, pages, next, dimensions, smaller, percent, larger, fit, turn, background, reload, fullscreen, find, more)
        for case let button as Tool in buttons.subviews {
            button.iconSize = 14
            button.f = WorkType.detail
        }
        previous.actionBlock = { [weak self] in self?.step(-1) }
        next.actionBlock = { [weak self] in self?.step(1) }
        pages.actionBlock = { [weak self] in self?.goToPrompt() }
        fit.actionBlock = { [weak self] in self?.fitPage() }
        smaller.actionBlock = { [weak self] in self?.zoom(0.8) }
        larger.actionBlock = { [weak self] in self?.zoom(1.25) }
        percent.actionBlock = { [weak self] in self?.setScale(1) }
        turn.actionBlock = { [weak self] in self?.rotate() }
        background.actionBlock = { [weak self] in self?.switchPaper() }
        fullscreen.actionBlock = { [weak self] in self?.toggleFullscreen() }
        reload.actionBlock = { [weak self] in self?.refresh() }
        more.actionBlock = { [weak self] in self?.menu() }
        find.actionBlock = { [weak self] in self?.showFind() }
        retry.actionBlock = reload.actionBlock
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        empty.lineBreakMode = .byWordWrapping
        scroll.isHidden = true
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        extent.wantsLayer = true
        extent.addSubview(canvas)
        scroll.documentView = extent
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(positionCanvas),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        searchBar.isHidden = true
        searchBar.add(query, matchStatus, back, forward, dismiss)
        query.placeholderString = "在 PDF 中查找"
        query.sendsSearchStringImmediately = false
        query.sendsWholeSearchString = true
        query.target = self
        query.action = #selector(submit)
        dismiss.actionBlock = { [weak self] in self?.hideFind() }
        back.actionBlock = { [weak self] in self?.search(backwards: true) }
        forward.actionBlock = { [weak self] in self?.search() }
        message("正在打开…")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    func focus() { if visible { window?.makeFirstResponder(self) } }

    func activate() {
        guard !visible, !disposed else { return }
        visible = true
        if let file { decode(file); return }
        message(store.remote ? "正在读取远程文件…" : "正在打开…")
        source.load(path, store: store, progress: { [weak self] value in
            self?.empty.stringValue = "正在读取远程文件     \(Int(value * 100))%"
        }) { [weak self] result in
            guard let self, self.visible else { return }
            switch result {
            case .success(let url):
                self.file = url
                self.decode(url)
            case .failure(let error):
                self.message(error.localizedDescription, failed: true)
            }
        }
    }
    private func decode(_ file: URL) {
        message("正在加载 " + format.uppercased() + "…")
        let svg = format == "svg", pdf = isPDF
        let job = BlockOperation()
        job.addExecutionBlock { [weak self, weak job] in
            guard let job, !job.isCancelled else { return }
            autoreleasepool {
                do {
                    if pdf {
                        guard let doc = PDFDocument(url: file), !doc.isLocked, doc.pageCount > 0 else {
                            throw KError("无法打开 PDF，请确认文件有效且未加密。")
                        }
                        kdAsync { [weak self] in
                            if !job.isCancelled { self?.display(doc) }
                        }
                    } else {
                        let image = try PreviewImage.read(file, svg: svg)
                        kdAsync { [weak self] in
                            if !job.isCancelled { self?.display(image) }
                        }
                    }
                } catch {
                    kdAsync { [weak self] in
                        if !job.isCancelled { self?.message(error.localizedDescription, failed: true) }
                    }
                }
            }
        }
        decoding = job
        Self.decode.addOperation(job)
    }
    func deactivate() {
        guard visible else { return }
        if isInFullScreenMode { toggleFullscreen() }
        visible = false
        decoding?.cancel()
        decoding = nil
        finding?.cancel()
        finding = nil
        matchStatus.stringValue = ""
        canvas.selection = nil
        canvas.page = nil
        pdf = nil
        scroll.isHidden = true
        canvas.image = nil
        extent.frame = .zero
        canvas.frame = .zero
        if file == nil {
            // Interrupt unfinished network reads when the preview loses focus.
            source.close()
            source = PreviewSource()
        }
        needsLayout = true
    }
    func close() {
        deactivate()
        disposed = true
        source.close()
        file = nil
    }
    func refresh(path: String? = nil) {
        let wasVisible = visible
        deactivate()
        if let path { self.path = path }
        source.close()
        source = PreviewSource()
        file = nil
        lastMatch = nil
        if wasVisible { activate() }
    }
    private func message(_ text: String, failed: Bool = false) {
        problem = failed ? text : nil
        if failed {
            scroll.isHidden = true
            canvas.page = nil
            canvas.image = nil
            canvas.selection = nil
            pdf = nil
        }
        empty.isHidden = false
        empty.stringValue = text
        empty.textColor = failed ? Ink.red : Ink.dim
        empty.toolTip = text
        retry.isHidden = !failed
        needsLayout = true
    }
    private func display(_ doc: PDFDocument) {
        guard visible else { return }
        pdf = doc
        empty.isHidden = true
        scroll.isHidden = false
        go(to: min(pageIndex, doc.pageCount - 1))
        needsLayout = true
    }
    private func display(_ image: PreviewImage) {
        guard visible else { return }
        canvas.image = image
        dimensions.stringValue = image.detail
        dimensions.toolTip = image.detail
        scroll.isHidden = false
        empty.isHidden = true
        needsLayout = true
        updateImage(center: true)
    }
    @objc private func positionCanvas() {
        guard ready else { return }
        let visibleRect = scroll.contentView.bounds.intersection(extent.bounds)
        if !visibleRect.isNull, canvas.frame != visibleRect {
            canvas.frame = visibleRect
            canvas.needsDisplay = true
        }
    }
    private func updateImage(center: Bool) {
        guard ready else { return }
        let viewport = scroll.contentView
        let space = viewport.bounds.size
        guard space.width > 0, space.height > 0 else { return }
        let size = canvas.dimensions
        guard size.width > 0, size.height > 0 else { return }
        if fitting {
            scale = max(0.00001, min((space.width - 26) / size.width, (space.height - 26) / size.height))
        }
        let before = extent.bounds.size, point = viewport.bounds
        let next = NSSize(width: max(space.width, ceil(size.width * scale)), height: max(space.height, ceil(size.height * scale)))
        let target = NSPoint(
            x: next.width * (center || before.width == 0 ? 0.5 : point.midX / before.width) - space.width / 2,
            y: next.height * (center || before.height == 0 ? 0.5 : point.midY / before.height) - space.height / 2)
        if extent.frame.size != next { extent.setFrameSize(next) }
        canvas.scale = scale
        canvas.needsDisplay = true
        viewport.scroll(to: viewport.constrainBoundsRect(NSRect(origin: target, size: space)).origin)
        scroll.reflectScrolledClipView(viewport)
        positionCanvas()
        percent.text = scale < 0.01 ? String(format: "%.2f%%", scale * 100) : "\(Int(round(scale * 100)))%"
        fit.active = fitting
    }

    func step(_ delta: Int) { go(to: pageIndex + delta) }
    func go(to index: Int) {
        guard let doc = pdf, index >= 0, index < doc.pageCount else { return }
        guard let p = doc.page(at: index), let ref = p.pageRef else {
            message("无法读取此页。", failed: true)
            return
        }
        let bounds = ref.getBoxRect(.cropBox)
        guard bounds.width > 0, bounds.height > 0, max(bounds.width, bounds.height) <= 1_000_000 else {
            message("PDF 页面尺寸无效。", failed: true)
            return
        }
        pageIndex = index
        canvas.page = p
        canvas.angle = pageTurns[index] ?? 0
        canvas.selection = nil
        pages.text = "\(index + 1) / \(doc.pageCount)"
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < doc.pageCount
        updateImage(center: true)
    }
    private func goToPrompt() {
        guard let doc = pdf, let raw = inputText("跳转到页", "\(pageIndex+1)", help: "共 \(doc.pageCount) 页", ok: "跳转"),
            let n = Int(raw), n > 0 else { return }
        go(to: n - 1)
    }
    func fitPage() {
        fitting = true
        updateImage(center: true)
    }
    func zoom(_ by: CGFloat) { setScale(scale * by) }
    private func setScale(_ value: CGFloat) {
        guard ready else { return }
        fitting = false
        let dimensions = canvas.dimensions
        let side = max(dimensions.width, dimensions.height)
        scale = min(24, 250_000 / side, max(1 / side, value))
        updateImage(center: false)
    }
    func rotate() {
        guard ready else { return }
        canvas.angle = (canvas.angle + 90) % 360
        if isPDF { pageTurns[pageIndex] = canvas.angle }
        updateImage(center: true)
    }
    private func switchPaper() {
        canvas.light.toggle()
        canvas.needsDisplay = true
    }
    private func toggleFullscreen() {
        if isInFullScreenMode { exitFullScreenMode(options: nil) }
        else if let screen = window?.screen ?? NSScreen.main {
            _ = enterFullScreenMode(screen, withOptions: [.fullScreenModeAllScreens: false])
        }
        fullscreen.iconName = isInFullScreenMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        focus()
        needsLayout = true
    }
    private func menu() {
        let m = workMenu()
        if ready {
            if isPDF {
                m.option("上一页") { self.step(-1) }
                m.option("下一页") { self.step(1) }
                m.option("跳转到页…") { self.goToPrompt() }
                m.option("查找文字") { self.showFind() }
                m.addItem(.separator())
            } else { m.option("切换图片背景") { self.switchPaper() } }
            m.option("放大") { self.zoom(1.25) }
            m.option("缩小") { self.zoom(0.8) }
            m.option("原始大小") { self.setScale(1) }
            m.option("适应窗口") { self.fitPage() }
            m.option("旋转") { self.rotate() }
        }
        m.option("重新载入") { self.refresh() }
        m.option("切换全屏") { self.toggleFullscreen() }
        m.pop(more)
    }

    override func layout() {
        super.layout()
        let offset: CGFloat = searchBar.isHidden ? 37 : 74
        buttons.place(0, 0, W, 36)
        border.place(0, offset - 1, W, 1)
        searchBar.place(0, 36, W, 37)
        query.place(10, 6, min(330, max(0, W - 188)), 25)
        matchStatus.place(query.frame.maxX + 10, 10, 76, 18)
        back.place(W - 87, 6, 25, 25)
        forward.place(W - 60, 6, 25, 25)
        dismiss.place(W - 33, 6, 25, 25)
        for v in buttons.subviews { v.isHidden = true }
        var x: CGFloat = 8
        func item(_ view: NSView, _ width: CGFloat = 28) {
            view.place(x, 5, width, 26)
            view.isHidden = false
            x += width + 3
        }
        let compact = W < (isPDF ? 510 : 415)
        if ready && isPDF && W >= 232 { item(previous); item(pages, 78); item(next); x += 8 }
        if ready && !isPDF && W >= 456 { item(dimensions, min(170, W - 300)) }
        if ready && W - x > (compact ? 201 : 258) {
            item(smaller); item(percent, 53); item(larger)
            if W - x > 95 { item(fit) }
            if !compact { item(turn); if isPDF { item(find) } else { item(background) } }
        }
        if !compact { x = W - 68; item(reload) }
        else if W >= 65 { x = W - 68; item(more) }
        x = max(0, W - 36)
        item(fullscreen)
        empty.place(10, H / 2 - 26, W - 20, 55)
        retry.place((W - 112) / 2, H / 2 + 34, 112, 28)
        if !isInFullScreenMode && W <= 0 { return }
        if !scroll.isHidden {
            scroll.place(0, offset, W, H - offset)
            updateImage(center: fitting)
        }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard visible, ready, !isHiddenOrHasHiddenAncestor else { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 53 {
            if !searchBar.isHidden { hideFind(); return true }
            if isInFullScreenMode { toggleFullscreen(); return true }
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option) {
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(1.25); return true
            case "-": zoom(0.8); return true
            case "f" where isPDF && !flags.contains(.shift): showFind(); return true
            case "g" where isPDF: search(backwards: flags.contains(.shift)); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123 where isPDF, 116 where isPDF: step(-1)
        case 124 where isPDF, 121 where isPDF: step(1)
        case 53 where isInFullScreenMode: toggleFullscreen()
        default: super.keyDown(with: event)
        }
    }

    // A separate, cancellable reader scans a page at a time. The foreground
    // view neither stalls nor holds the entire set of matching selections.
    func showFind() {
        guard isPDF else { return }
        searchBar.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(query)
        query.selectText(nil)
    }
    private func hideFind() {
        finding?.cancel()
        finding = nil
        matchStatus.stringValue = ""
        searchBar.isHidden = true
        needsLayout = true
        focus()
    }
    @objc private func submit() { search() }
    func search(backwards: Bool = false) {
        guard let file, let doc = pdf else { return }
        finding?.cancel()
        let text = query.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            canvas.highlight(nil)
            lastMatch = nil
            matchStatus.stringValue = ""
            return
        }
        let start = pageIndex
        let prior = lastQuery == text && lastMatch?.page == start ? lastMatch?.range : nil
        let count = doc.pageCount
        lastQuery = text
        matchStatus.stringValue = "正在查找…"
        let job = BlockOperation()
        finding = job
        job.addExecutionBlock { [weak self, weak job] in
            guard let job, !job.isCancelled else { return }
            var hit: (Int, NSRange)?
            var input: PDFDocument?
            for i in 0..<(count + (prior == nil ? 0 : 1)) {
                if job.isCancelled { return }
                let index = (start + (backwards ? -i : i) + count) % count
                hit = autoreleasepool {
                    // Drop PDFKit's internal page cache between bounded batches.
                    if i % 64 == 0 { input = PDFDocument(url: file) }
                    guard let input, input.pageCount == count,
                        let body = input.page(at: index)?.string as NSString? else { return nil }
                    var span = NSRange(location: 0, length: body.length)
                    if i == 0, let prior, NSMaxRange(prior) <= body.length {
                        if backwards { span.length = prior.location }
                        else { span.location = NSMaxRange(prior); span.length -= span.location }
                    }
                    let found = body.range(of: text, options: backwards ? [.caseInsensitive, .backwards] : [.caseInsensitive], range: span)
                    return found.location == NSNotFound ? nil : (index, found)
                }
                if hit != nil { break }
            }
            kdAsync { [weak self] in
                guard let self, !job.isCancelled, let pdf = self.pdf else { return }
                self.finding = nil
                guard let hit, let page = pdf.page(at: hit.0), NSMaxRange(hit.1) <= page.numberOfCharacters,
                    let selection = page.selection(for: hit.1) else {
                    self.canvas.highlight(nil)
                    self.matchStatus.stringValue = "未找到"
                    self.lastMatch = nil
                    return
                }
                self.lastMatch = hit
                self.go(to: hit.0)
                self.canvas.highlight(selection)
                self.matchStatus.stringValue = "第 \(hit.0 + 1) 页"
            }
        }
        Self.decode.addOperation(job)
    }
}
