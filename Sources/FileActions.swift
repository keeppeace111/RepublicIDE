import AppKit

extension Desk {
    // A modal dialog runs a nested event loop. Never submit to a reconnected
    // site, even when the displayed profile has the same name.
    func reviewDirectory(_ fs: Store, _ action: String, paths: [String], destination: String? = nil, note: String = "") -> Bool {
        guard fs.remote else { return true }
        guard fs === remote, !paths.isEmpty else { return false }
        var detail = fs.title + "\n" + paths.prefix(6).map { $0.debugDescription }.joined(separator: "\n")
        if paths.count > 6 { detail += "\n另有 \(paths.count - 6) 项" }
        if let destination { detail += "\n\n目标  " + destination.debugDescription }
        if !note.isEmpty { detail += "\n\n" + note }
        guard confirmDirectoryChange("确认" + action + "（\(paths.count) 项）？", detail, action) else {
            message("已取消" + action)
            return false
        }
        return fs === remote && fileBatch == nil
    }

    func setFileClipboard(_ clip: FileClipboard?) {
        fileClipboard = clip
        let paths = Set(clip.flatMap { $0.cut ? $0.nodes.map { $0.path } : nil } ?? [])
        for b in allBrowsers {
            b.cutPaths = clip?.store === b.store ? paths : []
        }
    }

    private func destination(_ b: Browser) -> String {
        guard b.selected.count == 1, let n = b.selected.first else { return b.folder }
        return n.dir && !n.link ? n.path : parentOf(n.path)
    }

    // Sidebars and transfer lists dispatch exactly the same file commands.
    func fileOptions(_ m: NSMenu, _ b: Browser) {
        guard let fs = b.store, fs === local || fs === remote else { return }
        m.autoenablesItems = false
        let valid = !b.selected.isEmpty && !b.selected.contains { $0.path == b.folder || $0.path == "/" }
        let ready = fileBatch == nil && !b.isLoading
        let clip = fileClipboard?.store === fs ? fileClipboard : nil
        func add(
            _ title: String, _ icon: String, _ command: FileCommand, _ key: String = "",
            enabled: Bool = true
        ) -> NSMenuItem {
            let entry = m.option(title, icon) { [weak self, weak b] in
                guard let self, let b, b.store === fs else { return }
                self.fileCommand(command, in: b)
            }
            entry.isEnabled = ready && enabled
            if !key.isEmpty { entry.keyEquivalent = key }
            return entry
        }
        if valid {
            _ = add("复制", "doc.on.doc", .copy, "c")
            _ = add("剪切", "scissors", .cut, "x")
        }
        let dest = destination(b)
        let pasteTitle = clip?.cut == true ? "粘贴并移动到此处" : "粘贴到此处"
        let paste = add(
            pasteTitle, "doc.on.clipboard", .paste, "v",
            enabled: clip?.store === fs && b.selected.count <= 1)
        paste.toolTip = dest
        if clip?.cut == true { _ = add("取消剪切", "xmark", .cancelCut) }
        if valid {
            _ = add("移动到…", "folder", .move)
            if b.selected.count == 1 { _ = add("重命名…", "pencil", .rename) }
            _ = add(fs.remote ? "删除…" : "移到废纸篓…", "trash", .remove, "\u{8}")
        }
        m.addItem(.separator())
        _ = add("新建文件…", "doc.badge.plus", .newFile)
        let folder = add("新建文件夹…", "folder.badge.plus", .newFolder, "n")
        folder.keyEquivalentModifierMask = [.command, .shift]
    }

    func fileCommand(_ command: FileCommand, in b: Browser) {
        guard let fs = b.store, fs === local || fs === remote else { return }
        guard fileBatch == nil && !b.isLoading else {
            message("请等待当前操作完成")
            return
        }
        let selected = topNodes(b.selected)
        let folder = destination(b)
        switch command {
        case .newFile, .newFolder:
            create(b, command == .newFolder, atSelection: b.selected.count == 1)
            return
        case .cancelCut:
            if fileClipboard?.cut == true && fileClipboard?.store === fs {
                setFileClipboard(nil)
                message("已取消剪切")
            }
            return
        case .paste:
            guard let clip = fileClipboard, clip.store === fs else {
                message(fs.remote ? "请先在当前服务器复制或剪切项目" : "请先在本地复制或剪切项目")
                return
            }
            guard b.selected.count <= 1 else {
                message("请选择一个目标目录或点列表空白处")
                return
            }
            runFileAction(clip.cut ? .move(folder) : .copy(folder), clip.nodes, fs)
            return
        default: break
        }
        guard !selected.isEmpty, !selected.contains(where: { $0.path == b.folder || $0.path == "/" }) else {
            message("请选择目录中的文件或文件夹")
            return
        }
        switch command {
        case .copy, .cut:
            let cut = command == .cut
            setFileClipboard(FileClipboard(store: fs, nodes: selected, cut: cut))
            let note = cut ? "已剪切" : "已复制"
            let side = fs.remote ? "远程" : "本地"
            message(note + " \(selected.count) 项  ·  选择\(side)文件夹，按 ⌘V 粘贴")
        case .move:
            guard
                let typed = promptForPath(
                    "移动 \(selected.count) 项到" + (fs.remote ? "远程" : "本地") + "文件夹", b.folder,
                    "目标文件夹必须已存在。可使用绝对路径、~/ 或相对当前目录的路径。同名项目不会被覆盖。", "移动"),
                !typed.isEmpty
            else { return }
            let target: String
            if !fs.remote && (typed == "~" || typed.hasPrefix("~/")) {
                target = (typed as NSString).expandingTildeInPath
            } else if typed == "~" || typed == "~/" {
                target = "."
            } else if typed.hasPrefix("~/") {
                target = String(typed.dropFirst(2))
            } else {
                target = typed.hasPrefix("/") ? typed : mergePath(b.folder, typed)
            }
            runFileAction(.move(target), selected, fs)
        case .rename:
            guard selected.count == 1 else {
                message("请先选中一个项目")
                return
            }
            let n = selected[0]
            guard let name = promptForPath("重命名", n.name, parentOf(n.path), "重命名"),
                name != n.name
            else { return }
            runFileAction(.rename(name), selected, fs)
        case .remove:
            guard selected.allSatisfy({ affected($0, fs).isEmpty }) else {
                report("请先关闭所选路径下的编辑标签，再删除。")
                return
            }
            let paths = selected.prefix(5).map { $0.path.debugDescription }.joined(separator: "\n")
            let extra = selected.count > 5 ? "\n另有 \(selected.count - 5) 项" : ""
            if !fs.remote {
                let note = paths + extra + "\n\n将整个项目移入 Mac 废纸篓，文件夹包含其中的所有内容。"
                guard confirmTrash("将 \(selected.count) 个本地项目移到废纸篓？", note) else { return }
                runFileAction(.delete, selected, fs)
                return
            }
            let folderWarning =
                selected.contains { $0.dir && !$0.link }
                ? "\n文件夹内的所有子目录、文件和隐藏项目都会被删除。符号链接只删除链接本身。" : ""
            let details =
                fs.title + "\n" + paths + extra + "\n" + folderWarning
                + "\n删除无法撤销。中途停止不会恢复已删除的项目。"
            guard confirmRemoteDeletion("永久删除 \(selected.count) 个远程项目？", details)
            else { return }
            runFileAction(.delete, selected, fs)
        default: break
        }
    }

    func runFileAction(_ action: FileAction, _ nodes: [Node], _ fs: Store) {
        guard fs === local || fs === remote, fileBatch == nil, !nodes.isEmpty else { return }
        if !action.copies {
            let buffers = nodes.flatMap { affected($0, fs) }
            if action.removes && !buffers.isEmpty {
                report("请先关闭所选路径下的编辑标签，再删除。")
                return
            }
            if buffers.contains(where: { $0.pager != nil }) {
                report("请先关闭所选路径下的大文件，再移动或重命名。")
                return
            }
            if buffers.contains(where: { $0.saving }) || !tabs.opening.isEmpty {
                message("请等待文件打开或保存完成")
                return
            }
        }
        if fs.remote && !action.removes {
            let destination: String
            switch action {
            case .copy(let dir), .move(let dir): destination = dir
            case .rename(let name): destination = mergePath(parentOf(nodes[0].path), name)
            case .delete: return // handled by the permanent deletion dialog
            }
            guard reviewDirectory(fs, action.verb, paths: nodes.map(\.path), destination: destination) else { return }
        }
        let reserved = bottom.queue.jobs.filter {
            (!fs.remote || $0.store === fs) && ($0.running || $0.resumable)
        }
        .map { $0.upload == fs.remote ? $0.dest : $0.item.path }
        let job = FileBatch(action, nodes, protectedPaths: reserved)
        batchStore = fs
        fileBatch = job
        stopFileAction.isHidden = false
        stopFileAction.isEnabled = true
        status.needsLayout = true
        notice?.cancel()
        notice = nil
        crumb.textColor = Ink.sky
        let verb = !fs.remote && action.removes ? "移到废纸篓" : action.verb
        crumb.stringValue = "正在" + verb + " \(job.nodes.count) 项…"
        fs.load({ [weak self] store in
            job.run(store) { [weak self] text in
                kdAsync { [weak self] in
                    guard self?.fileBatch === job else { return }
                    self?.crumb.stringValue = text
                }
            }
        }) { [weak self] outcome in
            guard let self, self.fileBatch === job else { return }
            self.fileBatch = nil
            self.batchStore = nil
            self.stopFileAction.isHidden = true
            self.status.needsLayout = true
            do {
                let result = try outcome.get()
                self.finishFileAction(job, result, fs)
            } catch { self.report(error.localizedDescription) }
        }
    }

    private func finishFileAction(_ job: FileBatch, _ result: FileResult, _ fs: Store) {
        guard fs === local || fs === remote else {
            return
        }
        let action = job.action
        let changes = action.copies ? [] : result.finished
        func remapped(_ path: String) -> String? {
            guard let change = changes.first(where: { insidePath(path, $0.item.path) }) else { return path }
            return change.destination.map { $0 + path.dropFirst(change.item.path.count) }
        }
        for buffer in tabs.buffers where buffer.store === fs {
            if let path = remapped(buffer.path), path != buffer.path {
                buffer.path = path
                if let preview = buffer.preview { preview.refresh(path: path) }
                else { buffer.editor.configure(fileName: buffer.title) }
                buffer.sync()
            }
        }
        tabs.needsLayout = true
        if let clip = fileClipboard, clip.store === fs, !changes.isEmpty {
            let remaining = clip.nodes.filter { n in
                !changes.contains {
                    insidePath(n.path, $0.item.path) || insidePath($0.item.path, n.path)
                }
            }
            setFileClipboard(
                remaining.isEmpty ? nil : FileClipboard(store: fs, nodes: remaining, cut: clip.cut))
        }
        if !fs.remote && !demo, let previous = UserDefaults.standard.string(forKey: "projectPath") {
            let next = remapped(previous)
            if previous != next { UserDefaults.standard.set(next, forKey: "projectPath") }
        }
        for b in allBrowsers where b.store === fs {
            var folder = b.folder
            if fs.remote, action.removes, result.error != nil, result.deleted > 0,
                let interrupted = job.nodes.dropFirst(result.finished.count).first,
                insidePath(folder, interrupted.path)
            {
                folder = parentOf(interrupted.path)
            }
            while remapped(folder) == nil && folder != "/" { folder = parentOf(folder) }
            b.openPaths = Set(b.openPaths.compactMap(remapped))
            if b.tree {
                for change in result.finished {
                    if let dest = change.destination { b.openPaths.insert(parentOf(dest)) }
                }
            }
            b.navigate(remapped(folder) ?? "/", preserve: true)
        }
        sync()
        let n = result.finished.count
        if let error = result.error {
            let detail =
                fs.remote && action.removes
                ? "已删除 \(result.deleted) 项，已删除的内容不会恢复。" : "已完成 \(n)/\(job.nodes.count) 项。"
            if job.stopped {
                message("操作已停止  ·  " + detail)
            } else {
                report(action.verb + "未完成。" + detail + "\n" + error)
            }
        } else {
            let last = result.finished.last
            let path = last?.destination ?? last?.item.path ?? ""
            let verb = !fs.remote && action.removes ? "移到废纸篓" : action.verb
            message("已" + verb + " " + (n == 1 ? path : "\(n) 项"))
        }
    }
}
