import AppKit

/// The text editor is the single source of truth. The data view owns only
/// a temporary index for the active tab. Changing the delimiter never rewrites it.
final class DataPane: Deck {
    static let tableExtensions: Set<String> = ["tsv", "csv", "tab", "tabular", "psv", "tsv2"]
    static let extensions = tableExtensions.union([
        "txt", "dat", "bed", "vcf", "gff", "gff3", "gtf", "log", "ssv", "out",
    ])
    private let editor: CodeEditor
    private let ext: String
    private(set) var dataMode: Bool
    private var choice: DataSeparator?
    private var detected: DataSeparator?
    private var header: Bool?
    private var changing = false
    private var visible = false
    private var paging = false
    private var firstText: String?
    private var fragment = false
    private var resumeTable = false
    var problem: ((String) -> Void)?
    let grid = DataGrid()
    private let toolbar = Deck(Ink.surface), footer = Deck(Ink.surface)
    private let topLine = Deck(Ink.edge), bottomLine = Deck(Ink.edge), divider = Deck(Ink.edge)
    private let addRow = Tool("plus", "", "在下方添加行")
    private let deleteRow = Tool("minus", "", "删除当前行")
    private let undo = Tool("arrow.uturn.backward", "", "撤销  ⌘Z")
    private let redo = Tool("arrow.uturn.forward", "", "重做  ⇧⌘Z")
    private let titleRow = Tool("tablecells", "首行表头", "切换首行表头")
    private let delimiter = Tool("", "自动", "选择数据分隔符")
    private let parseAs = Tool("", "分隔符", "指定分隔符并打开数据视图")
    private let options = Tool("ellipsis", "", "数据选项")
    private let stats = label("", 12, Ink.dim)
    private let textButton = Tool("", "文本", "以原始文本查看")
    private let dataButton = Tool("", "数据", "以表格查看")
    private let hint = label("", 11, Ink.dim)
    init(_ editor: CodeEditor, ext: String) {
        self.editor = editor
        self.ext = ext
        dataMode = Self.tableExtensions.contains(ext)
        super.init(Ink.paper)
        add(editor, grid.scroll, toolbar, footer)
        toolbar.add(addRow, deleteRow, divider, undo, redo, titleRow, delimiter, options, topLine)
        footer.add(textButton, dataButton, hint, bottomLine, parseAs)
        parseAs.tail = "chevron.down"
        parseAs.actionBlock = { [weak self] in if let self { self.pick(self.parseAs) } }
        for t in [addRow, deleteRow, undo, redo, titleRow, delimiter, options, textButton, dataButton] {
            t.f = WorkType.body
            t.iconSize = 14
        }
        delimiter.tail = "chevron.down"
        toolbar.add(stats)
        editor.sharedHistory.levelsOfUndo = 24
        grid.history = editor.sharedHistory
        editor.prepareText = { [weak self] in self?.showText(focus: false) ?? true }
        editor.dataChanged = { [weak self] in
            guard let self, !self.changing else { return }
            if !self.dataMode {
                self.detected = nil
                return
            }
            guard self.visible else { return }
            self.present(fresh: false)
        }
        grid.onPosition = { [weak self] r, c in
            self?.editor.onCursor?(r, c)
            self?.sync()
        }
        grid.mayEdit = { [weak editor] in editor?.isReadOnly == false }
        grid.edit = { [weak self] action in self?.apply(action) ?? false }
        titleRow.actionBlock = { [weak self] in self?.toggleHeader() }
        delimiter.actionBlock = { [weak self] in self?.pick() }
        options.actionBlock = { [weak self] in self?.showOptions() }
        addRow.actionBlock = { [weak self] in self?.grid.addRow() }
        deleteRow.actionBlock = { [weak self] in self?.grid.deleteRow() }
        undo.actionBlock = { [weak self] in self?.history(false) }
        redo.actionBlock = { [weak self] in self?.history(true) }
        textButton.actionBlock = { [weak self] in _ = self?.showText() }
        dataButton.actionBlock = { [weak self] in self?.showData() }
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { grid.detach() }

    func bindPage(_ page: PagedFile.Page, first: String) {
        paging = true
        grid.allowColumnMoves = false
        grid.continuous = true
        grid.firstLine = page.firstLine
        firstText = page.start <= 3 ? nil : first
        grid.inheritedTitles = nil
        grid.beginPage()
        let wasFragment = fragment
        fragment = page.fragment
        if fragment {
            if !wasFragment { resumeTable = dataMode }
            dataMode = false
        } else if wasFragment {
            dataMode = resumeTable
        }
        if visible && dataMode {
            present(fresh: false)
        } else {
            grid.reset(nil, header: false)
            sync()
        }
    }
    private func reset(_ page: DataSheet, fresh: Bool = false) {
        let localHeader = firstText == nil && header == true
        grid.reset(page, header: localHeader, fresh: fresh)
    }
    func focus() { if dataMode { grid.focus() } else { editor.focusEditor() } }
    func activate() {
        guard !visible else { return }
        visible = true
        if dataMode { present(fresh: false) }
    }
    func deactivate() {
        if !visible { return }
        guard commit() else { return }
        visible = false
        if dataMode { grid.reset(nil, header: false) }
    }
    func commit() -> Bool { grid.commit() }
    @discardableResult func showText(focus: Bool = true) -> Bool {
        if dataMode {
            guard commit() else { return false }
            let line = grid.selectedLine
            dataMode = false
            grid.reset(nil, header: false)
            sync()
            if focus {
                editor.stream?.changeView {
                    layoutSubtreeIfNeeded()
                    editor.reveal(NSRange(location: editor.offsetForLine(line), length: 0))
                }
            }
        }
        if focus { editor.focusEditor() }
        return true
    }
    func showData() {
        guard !fragment else { return }
        if !dataMode || grid.sheet == nil {
            let line = editor.selectedLine
            present(fresh: detected == nil && choice == nil)
            if dataMode {
                editor.stream?.changeView {
                    layoutSubtreeIfNeeded()
                    grid.locate(line: line, column: grid.col)
                }
            }
        }
        if dataMode { grid.focus() }
    }
    private func present(fresh: Bool) {
        guard !fragment else { return }
        do {
            if let firstText {
                // Never consume a later page's first record as a header.
                let initial = try? DataSheet(firstText, extension: ext, separator: choice ?? detected)
                if choice == nil { detected = initial?.separator }
                if header == nil { header = initial?.headerLikely ?? false }
                grid.inheritedTitles = nil
                if header == true, let initial, initial.rows > 0 {
                    grid.inheritedTitles = (0..<initial.columns).map { initial.value(0, $0) }
                }
            }
            let data = try DataSheet(editor.text, extension: ext, separator: choice ?? detected)
            if choice == nil { detected = data.separator }
            if header == nil { header = data.headerLikely }
            dataMode = true
            reset(data, fresh: fresh)
            sync()
            grid.select(grid.row, grid.col, reveal: false)
        } catch {
            dataMode = false
            grid.reset(nil, header: false)
            sync()
            problem?(error.localizedDescription)
            hint.stringValue = error.localizedDescription
        }
    }
    func changeSeparator(_ sep: DataSeparator?) {
        guard commit() else { return }
        choice = sep
        detected = nil
        header = nil
        present(fresh: true)
    }
    func toggleHeader() {
        guard let data = grid.sheet, commit(), let latest = grid.sheet else { return }
        header = !(header ?? data.headerLikely)
        if firstText != nil { present(fresh: false) } else { reset(latest) }
        grid.select(grid.row, grid.col)
        sync()
    }
    private func pick(_ sender: Tool? = nil) {
        let menu = workMenu()
        menu.option("自动识别") { [weak self] in self?.changeSeparator(nil) }.state = choice == nil ? .on : .off
        menu.addItem(.separator())
        for s in DataSeparator.allCases {
            menu.option(s.menu) { [weak self] in self?.changeSeparator(s) }.state = choice == s ? .on : .off
        }
        menu.pop(sender ?? delimiter)
    }
    private func showOptions() {
        let m = workMenu()
        m.option("分隔符…") { [weak self] in if let self { self.pick(self.options) } }
        m.option("首行作为表头") { [weak self] in self?.toggleHeader() }.state = header == true ? .on : .off
        m.addItem(.separator())
        m.option("插入行") { [weak self] in self?.grid.addRow() }
        m.option("删除当前行") { [weak self] in self?.grid.deleteRow() }.isEnabled = grid.row >= 0
        m.addItem(.separator())
        m.option("重置行高和列宽") { [weak self] in if let self, self.commit() { self.present(fresh: true) } }
        m.pop(options)
    }
    func history(_ redo: Bool) {
        guard !editor.isReadOnly, commit() else { return }
        let h = editor.sharedHistory
        if redo && h.canRedo { h.redo() } else if !redo && h.canUndo { h.undo() }
        sync()
    }
    @discardableResult func apply(_ action: DataGrid.Action) -> Bool {
        guard let data = grid.sheet, !editor.isReadOnly, !changing else { return false }
        let base = grid.base
        var r = grid.row
        var c = grid.col
        do {
            let output: String
            switch action {
            case .edit(let i, let j, let value):
                if value.utf8.elementsEqual(data.value(i + base, j).utf8) { return true }
                output = try data.setting(value, at: i + base, j)
            case .add(let i):
                r = i
                output = try data.adding(at: i + base)
            case .delete(let i):
                r = i
                output = data.deleting(i + base)
            case .moveRow(let i, let j):
                r = j
                output = data.movingRow(i + base, to: j + base)
            case .moveColumn(let i, let j):
                guard !paging else { throw KError("大文件保留全表列顺序。") }
                c = j
                output = try data.movingColumn(i, to: j)
            }
            let next = try DataSheet(output, extension: ext, separator: data.separator)
            changing = true
            defer { changing = false }
            guard editor.replaceFromGrid(output) else { throw KError("无法将数据写入编辑器，请确认文件未锁定。") }
            reset(next)
            grid.select(r, c)
            sync()
            return true
        } catch {
            problem?(error.localizedDescription)
            return false
        }
    }
    private func sync() {
        editor.isHidden = dataMode
        grid.scroll.isHidden = !dataMode
        toolbar.isHidden = !dataMode
        textButton.active = !dataMode
        dataButton.active = dataMode
        textButton.textColor = !dataMode ? Ink.sky : Ink.text
        dataButton.textColor = dataMode ? Ink.sky : Ink.text
        titleRow.active = header == true
        parseAs.isEnabled = !fragment
        dataButton.isEnabled = !fragment
        titleRow.toolTip = firstText == nil ? "切换首行表头" : "使用文件首行作为表头"
        deleteRow.isEnabled = grid.row >= 0
        undo.isEnabled = editor.sharedHistory.canUndo
        redo.isEnabled = editor.sharedHistory.canRedo
        let format = grid.sheet?.separator.rawValue ?? choice?.rawValue ?? "自动"
        delimiter.text = choice == nil ? "自动 · " + format : format
        stats.stringValue = paging ? "\(grid.columns) 列" : "\(grid.rows) 行  ×  \(grid.columns) 列"
        hint.stringValue = dataMode ? "双击编辑    拖动行号或列头移动    拖动边界调整大小" : ""
        if paging {
            hint.stringValue = fragment ? "长行按片段显示，原始内容完整保留" : (dataMode ? "双击编辑    拖动边界调整大小" : "⌘F 全文查找    ⌘L 跳转到行")
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let bottom: CGFloat = 31
        let top: CGFloat = dataMode ? 35 : 0
        editor.place(0, 0, W, H - bottom)
        grid.scroll.place(0, top, W, H - bottom - top)
        toolbar.place(0, 0, W, top)
        footer.place(0, H - bottom, W, bottom)
        bottomLine.place(0, 0, W, 1)
        topLine.place(0, top - 1, W, 1)
        textButton.place(6, 4, 47, 23)
        dataButton.place(55, 4, 47, 23)
        parseAs.isHidden = dataMode || W < 188
        parseAs.place(W - 85, 4, 79, 23)
        hint.place(119, 8, W - (dataMode ? 127 : 205), 17)
        guard dataMode else { return }
        addRow.place(7, 4, 28, 26)
        deleteRow.place(37, 4, 28, 26)
        divider.place(71, 8, 1, 18)
        undo.place(78, 4, 28, 26)
        redo.place(108, 4, 28, 26)
        stats.place(151, 9, W - 398, 19)
        options.place(W - 35, 4, 29, 26)
        delimiter.place(W - 139, 4, 100, 26)
        titleRow.place(W - 238, 4, 94, 26)
        stats.isHidden = W < 510
        titleRow.isHidden = W < 392
        undo.isHidden = W < 280
        redo.isHidden = W < 280
        divider.isHidden = W < 280
        delimiter.isHidden = W < 215
        addRow.isHidden = W < 110
        deleteRow.isHidden = W < 110
        grid.resized()
    }
}
