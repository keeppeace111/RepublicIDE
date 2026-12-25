import AppKit

/// Filter the cached listing as the user types. A path is resolved only on Return.
/// No recursive network traversal or file-content indexing is needed.
final class DirectoryLocator: Deck, NSSearchFieldDelegate {
    let field = NSSearchField()
    private let browser: Browser
    private let hint: String
    private var work: DispatchWorkItem?
    private var lastPath = ""
    private var lastStore: ObjectIdentifier?
    private var generation = 0
    init(_ browser: Browser, remote: Bool) {
        self.browser = browser
        let scope = remote ? "远程" : "本地"
        hint = browser.tree ? "筛选文件或输入路径" : "搜索" + scope + "文件或输入路径"
        super.init(.clear)
        add(field)
        field.placeholderString = hint
        field.setAccessibilityLabel("搜索" + scope + "目录")
        field.toolTip = "按名称筛选当前列表，输入路径后按回车定位。Esc 清空搜索。"
        field.font = WorkType.detail
        field.textColor = Ink.text
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        shade(Ink.paper, 5)
        kdBorder(Ink.edge)
        layer?.borderWidth = 1
        field.focusRingType = .none
        field.sendsWholeSearchString = false
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.target = self
        field.action = #selector(edited)
        field.isEnabled = false
        clipsToBounds = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let text = W < 195 ? "搜索或输入路径" : hint
        if field.placeholderString != text { field.placeholderString = text }
        let h = min(H, max(18, field.intrinsicContentSize.height))
        field.place(6, (H - h) / 2, W - 12, h)
    }
    func sync() {
        field.isEnabled = browser.store != nil
        let store = browser.store.map { ObjectIdentifier($0) }
        if lastPath != browser.folder || lastStore != store {
            lastPath = browser.folder
            lastStore = store
            clear()
        }
    }
    func focus() {
        guard field.isEnabled else { return }
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }
    func clear() {
        work?.cancel()
        generation += 1
        field.stringValue = ""
        if !browser.filter.isEmpty { browser.filter = "" }
    }
    func controlTextDidBeginEditing(_ obj: Notification) { kdBorder(Ink.blue) }
    func controlTextDidEndEditing(_ obj: Notification) { kdBorder(Ink.edge) }
    func controlTextDidChange(_ obj: Notification) { edited() }
    var query: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func isPath(_ s: String) -> Bool {
        s.contains("/") || s == "~" || s == "." || s == ".."
    }
    @objc func edited() {
        generation += 1
        work?.cancel()
        let s = query
        let match = isPath(s) ? "" : s
        guard match != browser.filter else { return }
        if (browser.cache[browser.folder]?.count ?? 0) <= 2000 || match.isEmpty {
            browser.filter = match
        } else {
            let id = generation
            let change = DispatchWorkItem { [weak self] in
                guard let me = self, me.generation == id else { return }
                me.browser.filter = match
            }
            work = change
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: change)
        }
    }
    func locate() {
        guard let fs = browser.store else { return }
        let q = query
        work?.cancel()
        generation += 1
        if q.isEmpty {
            clear()
            return
        }
        if !isPath(q) {
            if browser.filter != q { browser.filter = q }
            let candidates = browser.rows.indices.filter { browser.rows[$0].node.path != browser.folder }
            guard
                let i = candidates.first(where: {
                    browser.rows[$0].node.name.caseInsensitiveCompare(q) == .orderedSame
                }) ?? candidates.first
            else { return }
            let node = browser.rows[i].node
            browser.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            browser.table.scrollRowToVisible(i)
            if node.dir {
                clear()
                if browser.tree {
                    browser.openPaths.insert(node.path)
                    browser.flatten()
                    if let row = browser.rows.firstIndex(where: { $0.node.path == node.path }) {
                        browser.table.scrollRowToVisible(row)
                    }
                } else {
                    browser.navigate(node.path)
                }
            } else {
                window?.makeFirstResponder(browser.table)
            }
            return
        }
        let target: String
        if q == "~" || q.hasPrefix("~/") {
            target = fs.remote ? (q == "~" ? "." : String(q.dropFirst(2))) : (q as NSString).expandingTildeInPath
        } else {
            target = q.hasPrefix("/") ? q : mergePath(browser.folder, q)
        }
        let id = generation
        let epoch = browser.epoch
        fs.load({ fs -> Node in
            let p = try fs.resolve(target)
            guard let node = try fs.stat(p) else { throw KError("未找到该路径") }
            return node
        }) { [weak self] r in
            guard let me = self, me.generation == id, me.browser.epoch == epoch, me.browser.store === fs else {
                return
            }
            switch r {
            case .failure(let e): me.browser.onError?(e.localizedDescription)
            case .success(let n):
                me.clear()
                me.browser.navigate(n.dir ? n.path : parentOf(n.path), selectPath: n.dir ? nil : n.path)
            }
        }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.cancelOperation(_:)) {
            clear()
            window?.makeFirstResponder(browser.table)
            return true
        }
        if s == #selector(NSResponder.insertNewline(_:)) {
            locate()
            return true
        }
        return false
    }
}

extension Store {
    var nodeLabel: String { title.components(separatedBy: "  ·  ").first ?? title }
}

final class DirectoryPanel: Deck {
    let browser = Browser(tree: true)
    let title = Tool("", "", "", Ink.text)
    let plus = Tool("plus", "", "新建文件或文件夹")
    let reload = Tool("arrow.clockwise", "", "刷新目录")
    let more = Tool("ellipsis", "", "目录选项")
    let locator: DirectoryLocator
    let headings = Deck(Ink.surface)
    let nameHeading = label("名称", 12, Ink.dim)
    let sizeHeading = label("大小", 12, Ink.dim)
    let dateHeading = label("修改时间", 12, Ink.dim)
    let blank = Deck(Ink.frame)
    let hint = label("尚未连接服务器", 12, Ink.dim)
    let connect = Tool("server.rack", "连接服务器", "连接 SSH / SFTP", Ink.sky)
    let isRemote: Bool
    init(remote: Bool) {
        isRemote = remote
        locator = DirectoryLocator(browser, remote: remote)
        super.init(Ink.frame)
        title.text = remote ? "远程目录" : "本地目录"
        title.iconName = ""
        title.color = Ink.sky
        title.textColor = Ink.text
        title.f = WorkType.heading
        title.alignLeft = true
        if remote { title.clipping = .byTruncatingMiddle }
        title.iconSize = 15
        title.toolTip = remote ? "打开服务器菜单" : "选择本地目录"
        title.setAccessibilityLabel(title.text)
        for b in [plus, reload, more] { b.iconSize = 15 }
        connect.bg = Ink.hover
        hint.alignment = .center
        blank.add(hint, connect)
        browser.showDetails = remote
        browser.onViewport = { [weak self] width, offset in self?.layoutColumns(width, offset) }
        sizeHeading.alignment = .right
        dateHeading.alignment = .right
        headings.add(nameHeading, sizeHeading, dateHeading)
        add(browser, title, plus, reload, more, locator, headings, blank)
        reload.actionBlock = { [weak self] in self?.browser.refresh() }
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func layoutColumns(_ width: CGFloat, _ offset: CGFloat) {
        guard isRemote else { return }
        ListingDetails(width: width).placeHeadings(nameHeading, sizeHeading, dateHeading, y: 2)
        headings.setBoundsOrigin(NSPoint(x: offset, y: 0))
    }
    private func updateRemoteTitle() {
        guard isRemote else { return }
        let store = browser.store
        let full = store.map { "远程目录 · " + $0.nodeLabel } ?? "远程目录"
        let fits = (full as NSString).size(withAttributes: [.font: title.f]).width <= title.W - title.pad * 2
        let text = fits ? full : (store?.nodeLabel ?? full)
        if title.text != text { title.text = text }
    }
    func sync() {
        let ready = browser.store != nil
        if isRemote {
            updateRemoteTitle()
            title.toolTip = browser.store?.title ?? "打开服务器菜单"
            title.setAccessibilityLabel(browser.store.map { "远程目录 · " + $0.title } ?? "远程目录")
        }
        locator.sync()
        blank.isHidden = !isRemote || ready
        locator.isHidden = !ready && isRemote
        plus.isEnabled = ready
        reload.isEnabled = ready
        more.isEnabled = ready
        title.color = isRemote && ready ? Ink.green : Ink.sky
    }
    override func layout() {
        super.layout()
        let head: CGFloat = 38
        title.place(5, 4, W - 99, 30)
        updateRemoteTitle()
        plus.place(W - 91, 6, 26, 26)
        reload.place(W - 63, 6, 26, 26)
        more.place(W - 35, 6, 26, 26)
        locator.place(10, 39, W - 20, 27)
        let showHeadings = isRemote
        headings.isHidden = !showHeadings
        if showHeadings {
            headings.place(0, 73, W, 24)
            layoutColumns(browser.col.width, browser.scroll.contentView.bounds.minX)
        }
        let y: CGFloat = showHeadings ? 97 : 73
        browser.place(0, y, W, H - y)
        blank.place(0, head, W, H - head)
        let middle = (H - head) / 2
        hint.place(5, middle - 30, W - 10, 20)
        connect.place((W - 114) / 2, middle - 1, 114, 29)
    }
}
