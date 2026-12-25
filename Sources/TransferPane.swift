import AppKit

final class SideFiles: Deck {
    let files = Browser(tree: false)
    let locator: DirectoryLocator
    let header = Deck(Ink.frame)
    let countLabel = label("", 12, Ink.dim)
    let dragHint = label("", 12, Ink.dim)
    let columns = Deck(Ink.surface), name = label("名称", 12, Ink.dim)
    let size = label("大小", 12, Ink.dim), time = label("修改时间", 12, Ink.dim)
    let footer = Deck(Ink.frame)
    let path = Tool("desktopcomputer", "本地目录", "输入目录路径", Ink.dim)
    let up = Tool("arrow.up", "", "上级目录")
    let reload = Tool("arrow.clockwise", "", "刷新目录")
    let create = Tool("folder.badge.plus", "", "新建文件夹")
    let transfer = Tool()
    let offline = Deck(Ink.surface)
    let connect = Tool("plus", "新建连接", "连接 SSH / SFTP", .white)
    let offlineTitle = label("连接远程目录", 13, Ink.text, .medium)
    let offlineIcon = NSImageView()
    let remote: Bool
    private var location = ""
    init(remote: Bool) {
        self.remote = remote
        files.showDetails = true
        locator = DirectoryLocator(files, remote: remote)
        super.init(Ink.surface)
        add(files, header, columns, footer, offline)
        header.add(locator)
        columns.add(name, size, time)
        files.onViewport = { [weak self] width, offset in self?.layoutColumns(width, offset) }
        footer.add(countLabel, dragHint)
        dragHint.stringValue = remote ? "拖至左侧下载" : "拖至右侧上传"
        dragHint.alignment = .right
        dragHint.toolTip = "拖到文件夹可指定目标目录，拖到空白处传入当前目录。保留源文件。"
        size.alignment = .right
        time.alignment = .right
        transfer.bg = Ink.select
        transfer.f = WorkType.detail
        transfer.textColor = Ink.text
        files.onListingUpdated = { [weak self] in self?.updateCount() }
        header.add(path, up, reload, create, transfer)
        path.clipping = .byTruncatingMiddle
        path.iconName = remote ? "server.rack" : "desktopcomputer"
        path.textColor = Ink.text
        path.alignLeft = true
        path.pad = 9
        path.text = remote ? "远程目录" : "本地目录"
        path.tail = "chevron.down"
        transfer.iconName = remote ? "arrow.down.to.line" : "arrow.up.to.line"
        transfer.color = Ink.sky
        transfer.text = remote ? "下载" : "上传"
        transfer.toolTip = transfer.text + "所选文件或文件夹"
        transfer.iconSize = 14
        offlineIcon.image = kdSymbol("externaldrive.connected.to.line.below", 25)
        offlineIcon.contentTintColor = Ink.dim
        offline.add(offlineIcon, offlineTitle, connect)
        offlineTitle.alignment = .center
        connect.bg = C(kd: 0x3574D8)
        connect.iconSize = 13
        up.actionBlock = { [weak self] in self?.files.parent() }
        reload.actionBlock = { [weak self] in self?.files.refresh() }
        sync()
    }
    func updateCount() {
        let visible = files.rows.count
        let selected = files.table.numberOfSelectedRows
        let scope = files.filter.isEmpty ? "共 " : "匹配 "
        countLabel.stringValue =
            scope + String(visible) + " 项" + (selected > 0 ? "    ·    已选 " + String(selected) + " 项" : "")
    }
    func sync() {
        locator.sync()
        updateCount()
        let connected = files.store != nil
        offline.isHidden = !remote || connected
        [up, reload, create].forEach { $0.isEnabled = connected }
        location = remote ? files.folder : (files.folder as NSString).abbreviatingWithTildeInPath
        if !remote && location.hasSuffix("/ExampleProject")
            && (location.contains("/KiteDesk/") || location.contains("/KiteDesk-") || location.contains("/RepublicIDE-"))
        {
            location = "ExampleProject"
        }
        if location.count > 42 {
            let suffix = location.split(separator: "/").suffix(2).joined(separator: "/")
            location = "…/" + suffix
        }
        updatePath()
        path.toolTip =
            remote ? [files.store?.title, files.folder].compactMap { $0 }.joined(separator: "\n") : files.folder
        path.color = remote && connected ? Ink.green : Ink.dim
    }
    private func layoutColumns(_ width: CGFloat, _ offset: CGFloat) {
        ListingDetails(width: width).placeHeadings(name, size, time, y: 5)
        columns.setBoundsOrigin(NSPoint(x: offset, y: 0))
    }
    private func updatePath() {
        let concise = W < 385 && !files.folder.isEmpty ? leaf(files.folder) : location
        let prefix = remote ? (files.store?.nodeLabel ?? "远程") : "本地"
        let text = files.store == nil ? (remote ? "远程目录" : "本地目录") : prefix + "  " + concise
        if path.text != text { path.text = text }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        updatePath()
        header.place(0, 0, W, 76)
        path.place(3, 5, W - 97, 28)
        up.place(W - 91, 5, 27, 27)
        reload.place(W - 63, 5, 27, 27)
        create.place(W - 35, 5, 27, 27)
        locator.place(12, 39, W - 98, 27)
        transfer.place(W - 78, 39, 66, 27)
        columns.place(0, 77, W, 28)
        layoutColumns(files.col.width, files.scroll.contentView.bounds.minX)
        files.place(0, 106, W, H - 133)
        footer.place(0, H - 26, W, 26)
        countLabel.place(14, 5, W - 125, 17)
        dragHint.place(W - 109, 5, 95, 17)
        offline.place(0, 77, W, H - 77)
        let y = offline.H / 2
        offlineIcon.place(W / 2 - 16, y - 47, 32, 29)
        offlineTitle.place(5, y - 11, W - 10, 20)
        connect.place(W / 2 - 51, y + 20, 102, 28)
    }
}
final class TransferPane: Deck {
    let left = SideFiles(remote: false), right = SideFiles(remote: true)
    let terminal = TerminalPane()
    let divider = Handle(true)
    var ratio: CGFloat = 0.50
    let tabBar = Deck(Ink.frame), files = Tool("rectangle.split.2x1", "双栏目录", "本地 / 远程双栏", Ink.text),
        tasks = Tool("list.bullet", "队列"), log = Tool("text.alignleft", "日志")
    let pause = Tool("pause.fill", "暂停", "暂停并保留断点", Ink.gold)
    let resume = Tool("play.fill", "继续", "从最近确认的断点继续", Ink.green)
    let cancel = Tool("xmark.circle", "取消", "取消并清理未完成的临时文件")
    let clear = Tool("trash", "", "清除已结束的任务")
    let hide = Tool("xmark", "", "返回编辑器  ⌘2")
    let line = Deck(Ink.blue), grid = JobsGrid(), empty = label("没有传输任务", 13, Ink.dim)
    let queue = MoveQueue()
    var confirmResume: ((Job) -> Bool)?
    var mode = 0
    var messages = [String]()
    var online: Bool { right.files.store != nil }
    var activity: ((Int) -> Void)?
    var onReconnect: (() -> Void)?
    override init(_ bg: C = Ink.border) {
        super.init(bg)
        add(tabBar, left, right, grid, empty, divider)
        divider.resetSize = { [weak self] in
            self?.ratio = 0.50
            self?.needsLayout = true
        }
        divider.move = { [weak self] d in
            guard let me = self, me.W > 1 else { return }
            me.ratio = min(1, max(0, (me.left.W + d) / (me.W - 1)))
            me.needsLayout = true
        }
        tabBar.add(files, tasks, log, line, hide, pause, resume, cancel, clear)
        for (i, button) in [files, tasks, log].enumerated() {
            button.actionBlock = { [weak self] in self?.select(i) }
            button.iconSize = 15
        }
        for b in [pause, resume, cancel] {
            b.iconSize = 13
            b.f = WorkType.detail
        }
        pause.actionBlock = { [weak self] in
            guard let me = self, let j = me.grid.job else { return }
            me.queue.pause(j)
        }
        resume.actionBlock = { [weak self] in
            guard let me = self, let j = me.grid.job, j.resumable else { return }
            if j.store.client?.isConnected != true {
                if ask("需要重新连接", "重连原站点后，在队列中选择要继续的任务。", ["重新连接", "返回"]) == 0 { me.onReconnect?() }
                return
            }
            guard me.confirmResume?(j) == true, j.resumable else { return }
            me.queue.resume(j)
        }
        cancel.actionBlock = { [weak self] in
            guard let me = self, let j = me.grid.job else { return }
            guard ask("取消传输并丢弃断点？", j.item.name + "\n已传完的文件会保留。若想稍后继续，请选择暂停。", ["取消传输", "返回"], danger: true) == 0
            else { return }
            me.queue.discard(j)
        }
        clear.actionBlock = { [weak self] in
            guard let me = self else { return }
            if me.mode == 2 {
                me.messages.removeAll()
                me.update()
            } else {
                me.queue.prune()
            }
        }
        queue.refresh = { [weak self] in self?.update() }
        queue.conflict = { p in ask("目标已有同名文件", p + "\n替换将覆盖此文件内容。", ["替换", "跳过", "此任务全部替换", "取消任务"], danger: true)
        }
        grid.onSelection = { [weak self] in self?.controls() }
        grid.table.enter = { [weak self] in
            guard let me = self, me.mode == 1, let j = me.grid.job else { return }
            _ = ask(
                j.item.name,
                [j.store.title, j.item.path, "→ " + j.dest, j.state.rawValue + "   " + j.detail].joined(
                    separator: "\n"))
        }
        grid.table.rightMenu = { [weak self] in
            guard let me = self, me.mode == 1, let j = me.grid.job else { return nil }
            let m = workMenu()
            if j.resumable { m.option("继续传输", "play") { me.resume.fired() } }
            if j.state == .active || j.state == .waiting { m.option("暂停传输", "pause") { me.pause.fired() } }
            if j.running || j.resumable { m.option("取消并清理断点…", "xmark.circle") { me.cancel.fired() } }
            m.option("查看详情", "info.circle") { me.grid.table.enter?() }
            return m
        }
        grid.table.doubleAction = #selector(detail)
        grid.table.target = self
        empty.alignment = .center
        select(0)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func detail() { grid.table.enter?() }
    func record(_ s: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        messages.insert(stamp + "     " + s, at: 0)
        if messages.count > 150 { messages.removeLast() }
        if mode == 2 { update() }
    }
    func select(_ n: Int) {
        guard (0...2).contains(n) else { return }
        mode = n
        for (i, button) in [files, tasks, log].enumerated() {
            button.color = (n == i ? Ink.text : Ink.dim)
        }
        left.isHidden = n != 0
        right.isHidden = n != 0
        divider.isHidden = n != 0
        grid.isHidden = n != 1 && n != 2
        realignFocus()
        for b in [pause, resume, cancel] { b.isHidden = n != 1 }
        clear.isHidden = n != 1 && n != 2
        clear.toolTip = n == 2 ? "清空日志" : "清除已结束的任务"
        grid.table.deselectAll(nil)
        update()
        needsLayout = true
    }
    func realignFocus() {
        guard let v = window?.firstResponder as? NSView, v.isDescendant(of: self), v.isHiddenOrHasHiddenAncestor
        else { return }
        window?.makeFirstResponder(nil)
    }
    func controls() {
        let j = grid.job
        pause.isEnabled = j?.state == .active || j?.state == .waiting
        resume.isEnabled = j?.resumable == true
        cancel.isEnabled = pause.isEnabled || resume.isEnabled
        clear.isEnabled = mode == 2 ? !messages.isEmpty : queue.jobs.contains { !$0.running && !$0.resumable }
    }
    func update() {
        let active = queue.jobs.filter { $0.running || $0.resumable }.count
        activity?(active)
        tasks.toolTip = queue.jobs.first(where: { $0.state == .active })?.detail ?? "查看传输队列"
        tasks.text = "队列" + (active == 0 ? "" : "  \(active)")
        left.transfer.isEnabled = online
        right.transfer.isEnabled = online
        left.dragHint.isHidden = !online
        right.dragHint.isHidden = !online
        let selected = grid.job?.id
        grid.items = queue.jobs
        grid.messages = mode == 2 ? messages : nil
        empty.isHidden = (mode != 1 && mode != 2) || grid.count > 0
        empty.stringValue = mode == 2 ? "暂无日志" : "没有传输任务"
        if mode == 1 || mode == 2 {
            grid.reload()
            if mode == 1, grid.count > 0 {
                let i =
                    grid.items.firstIndex(where: { $0.id == selected }) ?? grid.items.firstIndex(where: {
                        $0.running || $0.resumable
                    }) ?? 0
                if grid.table.selectedRow != i {
                    grid.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                }
            }
        }
        controls()
    }
    override func layout() {
        super.layout()
        tabBar.place(0, 0, W, 38)
        files.place(5, 4, 96, 29)
        tasks.place(103, 4, 85, 29)
        log.place(190, 4, 63, 29)
        let b = [files, tasks, log][mode]
        line.place(b.frame.minX + 9, 36, b.W - 18, 2)
        hide.place(W - 33, 5, 27, 27)
        clear.place(W - 64, 5, 27, 27)
        cancel.place(W - 129, 5, 61, 27)
        resume.place(W - 192, 5, 61, 27)
        pause.place(W - 255, 5, 61, 27)
        let split = round(max(0, W - 1) * ratio)
        divider.place(max(0, min(W - 7, split - 3)), 39, min(7, W), H - 39)
        left.place(0, 39, split, H - 39)
        right.place(split + 1, 39, W - split - 1, H - 39)
        grid.place(0, 39, W, H - 39)
        empty.place(0, H / 2 + 5, W, 24)
    }
}
