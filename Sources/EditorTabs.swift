import AppKit

final class Buffer {
    var store: Store
    var path: String
    var original: Data
    var dirty = false
    var sourceLabel: String?
    var saving = false
    var dataPane: DataPane?
    var pager: PageEditor?
    func finishCell() -> Bool { dataPane?.commit() ?? true }
    var row = 1, col = 1
    lazy var editor = CodeEditor()
    let preview: PreviewPane?
    var content: NSView {
        if let preview { return preview }
        if let pager { return pager }
        if let dataPane { return dataPane }
        return editor
    }
    func focus() {
        if pager?.busy == true { return }
        if let preview { preview.focus() } else if let dataPane { dataPane.focus() } else { editor.focusEditor() }
    }
    let tab = Tool(), close = Tool("xmark", "", "关闭标签")
    var title: String { leaf(path) }
    var location: String { store.remote ? store.title + "\n" + path : path }
    var bom: Bool { original.starts(with: [0xef, 0xbb, 0xbf]) }
    init(_ fs: Store, _ p: String, _ data: Data, _ text: String, previewing: Bool = false) {
        preview = previewing ? PreviewPane(path: p, store: fs) : nil
        store = fs
        path = p
        original = data
        tab.clipping = .byTruncatingMiddle
        tab.alignLeft = true
        tab.pad = 12
        tab.textColor = Ink.text
        tab.rounded = 0
        tab.iconSize = 15
        close.iconSize = 11
        if preview == nil {
            editor.configure(fileName: title)
            editor.text = text
            let ext = Node(p).ext
            if DataPane.extensions.contains(ext) { dataPane = DataPane(editor, ext: ext) }
        }
        sync()
    }
    func bindPages(_ file: PagedFile, page: PagedFile.Page) {
        dataPane?.bindPage(page, first: file.firstText)
        pager = PageEditor(file, page: page, buffer: self)
    }
    func sync() {
        let type = Node(path).kind
        tab.iconName = store.remote ? "cloud" : type.0
        tab.color = store.remote ? Ink.sky : type.1
        tab.text = sourceLabel.map { $0 + " · " + title } ?? title
        tab.toolTip = store.title + "  ·  " + path
        close.iconName = dirty ? "circle.fill" : "xmark"
        close.color = dirty ? Ink.sky : Ink.dim
        close.iconSize = dirty ? 8 : 11
    }
}
final class Tabs: Deck {
    var buffers = [Buffer]()
    var current: Buffer?
    var opening = Set<String>()
    var status: ((String) -> Void)?
    var fileBusy: ((Store) -> Bool)?
    var error: ((String) -> Void)?
    var changed: (() -> Void)?
    var saved: ((Store, String) -> Void)?
    var confirmRemoteSave: (Buffer) -> Bool = { b in
        let note = b.pager == nil ? "将替换服务器上的原文件。" :
            "总字节数不变时，服务器会先记录恢复日志，再原位写入修改。长度改变时将合并并替换原文件。"
        return ask("保存到远程服务器？", b.location + "\n" + note, ["保存到服务器", "取消"]) == 0
    }
    let editAlert = Deck(DeskTheme.color(0x273655,0xE6F0FF))
    let editMessage = label("", 12, Ink.text)
    let editIcon = NSImageView()
    let stepBack = Tool("arrow.uturn.backward","撤销","撤销上一步  ⌘Z",Ink.text)
    func undoEdit() {
        guard let b = current, b.preview == nil, !b.saving, b.finishCell() else { return }
        if let pane = b.dataPane { pane.history(false) }
        else if b.editor.sharedHistory.canUndo { b.editor.sharedHistory.undo() }
        else { status?("没有可撤销的操作") }
        needsLayout = true
    }
    let selectedBack = Deck(Ink.paper), bar = Deck(Ink.frame), line = Deck(Ink.blue),
        more = Tool("chevron.down", "", "所有已打开文件"), saveButton = Tool("square.and.arrow.down", "", "保存  ⌘S")
    let welcome = Deck(Ink.paper), intro = label("RepublicIDE", 25, Ink.dim, .semibold),
        openFolder = Tool("folder", "打开本地目录   ⇧⌘O", "打开本地目录", Ink.sky),
        connect = Tool("server.rack", "连接服务器   ⇧⌘K", "连接 SSH / SFTP", Ink.sky)
    override init(_ bg: C = Ink.paper) {
        super.init(bg)
        add(welcome, bar)
        welcome.add(intro, openFolder, connect)
        add(editAlert)
        editAlert.add(editIcon,editMessage)
        editAlert.isHidden = true
        editIcon.image = kdSymbol("info.circle.fill",15)
        editIcon.contentTintColor = Ink.sky
        bar.add(selectedBack, more, stepBack, saveButton, line)
        stepBack.iconSize = 13
        stepBack.actionBlock = { [weak self] in self?.undoEdit() }
        saveButton.bg = C(kd:0x3268C7)
        saveButton.color = .white
        saveButton.textColor = .white
        saveButton.iconSize = 14
        saveButton.f = WorkType.heading
        intro.alignment = .center
        more.actionBlock = { [weak self] in self?.allMenu() }
        saveButton.actionBlock = { [weak self] in self?.save() }
        welcome.arrange = { [weak self] w, h in
            guard let me = self else { return }
            me.intro.place(0, h / 2 - 66, w, 37)
            me.openFolder.place(w / 2 - 96, h / 2 - 10, 192, 30)
            me.connect.place(w / 2 - 96, h / 2 + 26, 192, 30)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func allMenu() {
        let m = workMenu()
        for b in buffers {
            let i = m.option(b.title + "   ·   " + b.store.title) { [weak self] in self?.choose(b) }
            i.state = current === b ? .on : .off
        }
        m.pop(more)
    }
    private enum Opened {
        case small(Data, String)
        case paged(PagedFile, PagedFile.Page)
    }
    func open(_ p: String, store: Store) {
        if let b = buffers.first(where: { $0.path == p && $0.store === store }) {
            choose(b)
            return
        }
        if fileBusy?(store) == true {
            status?("请等待文件操作完成")
            return
        }
        if PreviewPane.supports(p) {
            do {
                try reserveTab()
                attach(Buffer(store, p, Data(), "", previewing: true))
            } catch { self.error?(error.localizedDescription) }
            return
        }
        let key = "\(ObjectIdentifier(store)):" + p
        if opening.contains(key) { return }
        opening.insert(key)
        store.load({ fs -> Opened in
            if let entry = try fs.stat(p), entry.size > Int64(inlineEditThreshold) {
                let file = try PagedFile(store: fs, path: p)
                #if !SFTP_TEST
                if fs.remote {
                    let bytes = formatBytes(entry.size)
                    file.approveScan = { why in
                        DispatchQueue.main.sync {
                            ask("允许在本机分块扫描？", why + "\n\n" + p +
                                "\n本次打开期间将改用 SFTP 分块读取。一次全文搜索最多可能读取整份文件（" + bytes +
                                "）。取消后可以继续查看当前内容。", ["允许本次打开", "取消"], danger:true) == 0
                        }
                    }
                }
                #endif
                return .paged(file, try file.window(0))
            }
            let data = try fs.read(p)
            let clean = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data.dropFirst(0)
            guard !data.contains(0), let t = String(data: clean, encoding: .utf8) else {
                throw KError("仅能编辑 UTF-8 文本。二进制文件请通过传输面板复制。")
            }
            return .small(data, t)
        }) { [weak self] res in
            guard let me = self else { return }
            me.opening.remove(key)
            do {
                let source = try res.get()
                try me.reserveTab()
                let b: Buffer
                switch source {
                case .small(let data, let t): b = Buffer(store, p, data, t)
                case .paged(let file, let page):
                    b = Buffer(store, p, Data(), page.text)
                    b.bindPages(file, page: page)
                    b.pager?.run = { [weak b, weak me] action in
                        if let b { me?.processPage(b, action: action) }
                    }
                }
                b.editor.onChange = { [weak b, weak me] value in
                    guard let b = b else { return }
                    b.pager?.edited(value)
                    // Undoing a local edit back to the saved bytes dismisses the notice.
                    var dirty = true
                    if b.pager == nil && (b.editor.sharedHistory.isUndoing || b.editor.sharedHistory.isRedoing) {
                        dirty = !value.utf8.elementsEqual(b.original.dropFirst(b.bom ? 3 : 0))
                    } else if let pager = b.pager, !b.saving && !pager.file.dirty {
                        dirty = !value.utf8.elementsEqual(pager.page.text.utf8)
                    }
                    if b.dirty != dirty {
                        b.dirty = dirty
                        b.sync()
                        me?.changed?()
                    }
                    me?.needsLayout = true
                }
                b.editor.onCursor = { [weak b, weak me] row, col in
                    b?.row = row
                    b?.col = col
                    if me?.current === b { me?.changed?() }
                }
                me.attach(b)
                if b.pager?.file.recovered == true {
                    me.status?("已恢复上次保存中断前的内容    ·    " + b.title)
                }
            } catch { me.error?(error.localizedDescription) }
        }
    }
    private func reserveTab() throws {
        guard commitCurrentEdit() else { throw KError("请先完成当前单元格的编辑。") }
        guard buffers.count >= 12 else { return }
        guard let spare = buffers.first(where: { !$0.dirty && !$0.saving && $0 !== current })
        else { throw KError("请先保存并关闭一个标签页") }
        close(spare)
    }
    private func attach(_ b: Buffer) {
        b.tab.actionBlock = { [weak self, weak b] in if let b { self?.choose(b) } }
        b.close.actionBlock = { [weak self, weak b] in if let b { self?.close(b) } }
        b.dataPane?.problem = { [weak self] in self?.status?($0) }
        buffers.append(b)
        bar.add(b.tab, b.close)
        choose(b)
    }
    private(set) var previewVisible = true
    func showPreview(_ value: Bool) {
        guard value != previewVisible else { return }
        previewVisible = value
        if value {
            current?.preview?.activate()
            current?.dataPane?.activate()
        } else {
            current?.preview?.deactivate()
            current?.dataPane?.deactivate()
        }
    }
    func choose(_ b: Buffer?) {
        if current !== b {
            guard commitCurrentEdit() else { return }
            current?.preview?.deactivate()
            current?.dataPane?.deactivate()
            current?.content.removeFromSuperview()
            current = b
        }
        welcome.isHidden = b != nil
        if let b = b {
            if b.content.superview == nil { add(b.content) }
            if previewVisible {
                b.preview?.activate()
                b.dataPane?.activate()
            }
            b.focus()
        }
        needsLayout = true
        changed?()
    }
    func commitCurrentEdit() -> Bool { current?.finishCell() ?? true }
    func close(_ b: Buffer, force: Bool = false) {
        if b.saving || (!force && b.finishCell() == false) { return }
        if b.dirty && !force {
            let answer = ask("保存对 “" + b.title + "” 的更改？", b.location, ["保存", "取消", "放弃更改"])
            if answer == 0 {
                save(b, closeAfter: true)
                return
            }
            if answer != 2 { return }
        }
        b.preview?.close()
        buffers.removeAll { $0 === b }
        b.tab.removeFromSuperview()
        b.close.removeFromSuperview()
        if current === b { choose(buffers.last) }
        needsLayout = true
    }
    func save(_ buffer: Buffer? = nil, closeAfter: Bool = false) {
        guard let b = buffer ?? current, !b.saving, b.finishCell() != false else { return }
        if b.preview != nil {
            status?("预览为只读，原文件保持不变")
            return
        }
        if fileBusy?(b.store) == true {
            status?("请等待文件操作完成")
            return
        }
        if !b.dirty {
            status?("文件已保存")
            return
        }
        if b.store.remote && !closeAfter && !confirmRemoteSave(b) {
            status?("已取消保存，修改仍保留")
            return
        }
        if b.pager != nil {
            processPage(b, action: .save(closeAfter))
            return
        }
        var data = Data()
        if b.bom { data.append(contentsOf: [0xef, 0xbb, 0xbf]) }
        data.append(Data(b.editor.text.utf8))
        let base = b.original
        let p = b.path
        let location = b.location
        let writing = data
        b.saving = true
        needsLayout = true
        status?("正在保存 " + b.title)
        b.store.load({ fs -> Bool in
            guard let node = try fs.stat(p), !node.link, !node.dir else { throw KError("原文件已移动或是链接，请使用另存为。") }
            if try node.size != Int64(base.count) || fs.read(p, limit: max(base.count, inlineEditThreshold)) != base
            {
                let replace = DispatchQueue.main.sync {
                    ask("原文件已被其他程序修改", location + "\n继续保存将覆盖其他改动。", ["仍然覆盖", "取消"], danger: true) == 0
                }
                if !replace { return false }
            }
            try fs.write(writing, p, overwrite: true)
            return true
        }) { [weak self] result in
            b.saving = false
            self?.needsLayout = true
            guard let me = self else { return }
            do {
                if try !result.get() {
                    me.status?("已取消保存")
                    return
                }
                b.original = writing
                let writtenText = writing.dropFirst(b.bom ? 3 : 0)
                b.dirty = !writtenText.elementsEqual(b.editor.text.utf8)
                b.sync()
                me.changed?()
                me.status?("已保存 " + b.title)
                me.saved?(b.store, p)
                if closeAfter && !b.dirty { me.close(b) }
            } catch { me.error?(error.localizedDescription) }
        }
    }
    func saveCopy() {
        guard let b = current, !b.saving, b.finishCell() != false else { return }
        guard b.preview == nil else {
            status?("如需本地副本，请在文件目录中复制或下载。")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = b.title
        panel.title = "另存为本地副本"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if b.pager != nil {
            processPage(b, action: .copy(url))
            return
        }
        do {
            var data = Data()
            if b.bom { data.append(contentsOf: [0xef, 0xbb, 0xbf]) }
            data.append(Data(b.editor.text.utf8))
            try data.write(to: url, options: .atomic)
            status?("副本已保存至 " + url.path)
        } catch { self.error?(error.localizedDescription) }
    }
    override func layout() {
        super.layout()
        bar.place(0, 0, W, 38)
        welcome.place(0, 39, W, H - 39)
        let editable = current != nil && current?.preview == nil
        let dirty = editable && current?.dirty == true
        let n = buffers.count
        let tip: CGFloat = dirty ? 32 : 0
        editAlert.isHidden = !dirty
        if dirty, let b = current {
            editAlert.place(0,39,W,tip)
            editIcon.place(13,8,16,16)
            editMessage.place(37,5,W-45,22)
            editMessage.stringValue = b.store.remote
                ? "已修改，尚未保存到 " + b.store.title + "    ·    " + b.title
                : "已修改，尚未保存    ·    " + b.title
            editMessage.toolTip = b.location
        }
        if current?.preview?.isInFullScreenMode != true { current?.content.place(0,39+tip,W,H-39-tip) }
        let narrow = W < 380
        let sw: CGFloat = narrow ? 32 : 76, uw: CGFloat = narrow ? 30 : 68
        saveButton.text = narrow ? "" : "保存"
        saveButton.place(W-sw-7,5,sw,28)
        saveButton.isHidden = !editable
        saveButton.isEnabled = editable && current?.saving != true
        stepBack.text = narrow ? "" : "撤销"
        stepBack.place(W-sw-uw-12,5,uw,28)
        stepBack.isHidden = !editable
        stepBack.isEnabled = editable && current?.saving != true &&
            (dirty || current?.editor.sharedHistory.canUndo == true)
        let edge = editable ? W-sw-uw-44 : W-35
        more.place(edge,5,25,28)
        more.isHidden = n == 0
        let limit = max(44,edge-4)
        let sites = buffers.map(\.store).filter(\.remote)
        let multipleSites = Set(sites.map(\.title)).count > 1
        let visible = max(1, Int(limit / (multipleSites ? 158 : 112)))
        let idx = buffers.firstIndex(where: { $0 === current }) ?? 0
        let start = max(0, idx - visible + 1)
        let width = min(194, floor(limit / CGFloat(max(1, min(n, visible)))))
        line.isHidden = current == nil
        selectedBack.isHidden = current == nil
        for (i, b) in buffers.enumerated() {
            let show = (start..<(start + visible)).contains(i)
            b.tab.isHidden = !show
            b.close.isHidden = !show
            var source: String?
            if multipleSites && b.store.remote {
                let host = b.store.nodeLabel
                let shared = sites.contains { $0.title != b.store.title && $0.nodeLabel == host }
                source = shared ? b.store.title : host
            } else if buffers.contains(where: { $0.title == b.title && $0.store.remote != b.store.remote }) {
                source = b.store.remote ? "远程" : "本地"
            }
            if b.sourceLabel != source {
                b.sourceLabel = source
                b.sync()
            }
            guard show else { continue }
            let x = CGFloat(i - start) * width
            b.tab.textColor = b === current ? Ink.text : Ink.dim
            b.tab.f = WorkType.body
            b.tab.bg = nil
            b.tab.place(x, 0, width - 26, 37)
            b.close.place(x + width - 26, 9, 20, 20)
            if b === current {
                selectedBack.place(x, 0, width, 36)
                line.place(x, 36, width, 2)
            }
        }
    }
}
