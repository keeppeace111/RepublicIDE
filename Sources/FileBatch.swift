import Foundation

enum FileCommand { case copy, cut, paste, rename, remove, newFile, newFolder, move, cancelCut }

/// References stay inside the app. Store identity confines a cut to the
/// original local volume or SFTP session, including after a reconnect.
struct FileClipboard {
    let store: Store
    let nodes: [Node]
    let cut: Bool
}

func insidePath(_ path: String, _ parent: String) -> Bool {
    path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/")
}

func topNodes(_ items: [Node]) -> [Node] {
    let dirs = Set(items.filter { $0.dir && !$0.link }.map { $0.path })
    var seen = Set<String>()
    return items.filter { item in
        guard seen.insert(item.path).inserted else { return false }
        var path = parentOf(item.path)
        while !path.isEmpty && path != "/" {
            if dirs.contains(path) { return false }
            path = parentOf(path)
        }
        return true
    }
}

enum FileAction {
    case copy(String)
    case move(String)
    case rename(String)
    case delete
    var verb: String {
        switch self {
        case .copy: return "复制"
        case .move: return "移动"
        case .rename: return "重命名"
        case .delete: return "删除"
        }
    }
    var renames: Bool {
        if case .rename = self { return true }
        return false
    }
    var removes: Bool {
        if case .delete = self { return true }
        return false
    }
    var copies: Bool {
        if case .copy = self { return true }
        return false
    }
}

struct FileChange {
    let item: Node
    let destination: String?
}

struct FileResult {
    var finished: [FileChange] = []
    var error: String?
    var deleted: Int64 = 0
}

/// All disk operations run on the Store queue. Only the cancellation flag is
/// shared with the UI. Report successful parents even if a later operation fails.
final class FileBatch {
    let action: FileAction
    let nodes: [Node]
    private let lock = NSLock()
    private var cancelled = false
    private var lastUpdate: TimeInterval = 0
    private let protectedPaths: [String]

    init(_ action: FileAction, _ items: [Node], protectedPaths: [String] = []) {
        self.action = action
        nodes = topNodes(items)
        self.protectedPaths = protectedPaths
    }

    func cancel() { lock.withLock { cancelled = true } }
    var stopped: Bool { lock.withLock { cancelled } }
    private func check() throws {
        if stopped { throw KError("操作已停止") }
    }

    private func checkProtected(_ path: String) throws {
        if protectedPaths.contains(where: { insidePath($0, path) || insidePath(path, $0) }) {
            throw KError("路径属于未完成的传输任务，请先完成或取消该任务。\n" + path)
        }
        let name = leaf(path)
        if name.hasPrefix(".kitedesk-") && name.hasSuffix(".part") {
            throw KError("请在传输队列中管理临时文件。")
        }
    }

    private func verify(_ n: Node, _ fs: Store) throws {
        guard n.path.hasPrefix("/"), n.path != "/", validName(n.name),
            n.path.split(separator: "/").allSatisfy({ $0 != ".." && $0 != "." }),
            try fs.resolve(parentOf(n.path)) == parentOf(n.path),
            let current = try fs.stat(n.path), current.dir == n.dir, current.link == n.link,
            n.dir || n.link || current.size == n.size,
            n.modified == nil || current.modified == n.modified
        else { throw KError("路径或内容已改变，请刷新后重新选择。\n" + n.path) }
    }

    private func prepare(_ fs: Store) throws -> [FileChange] {
        try check()
        guard !nodes.isEmpty else { throw KError("请先选择文件或文件夹") }
        var folder = ""
        switch action {
        case .copy(let p), .move(let p):
            guard !p.isEmpty else { throw KError("请输入目标文件夹") }
            folder = try fs.resolve(p)
            guard let d = try fs.stat(folder), d.dir, !d.link else { throw KError("目标目录不存在") }
        case .rename(let name):
            guard validName(name), nodes.count == 1 else { throw KError("名称无效") }
            folder = parentOf(nodes[0].path)
        case .delete: break
        }
        var reserved = Set<String>()
        return try nodes.map { n in
            try check()
            try verify(n, fs)
            try checkProtected(n.path)
            if action.removes { return FileChange(item: n, destination: nil) }
            if n.dir && insidePath(folder, n.path) { throw KError("目标不能是源文件夹本身或它的子目录。") }
            var name = n.name
            if case .rename(let newName) = action { name = newName }
            var target = mergePath(folder, name)
            if !action.copies && target == n.path { throw KError("该项目已经在目标位置。\n" + target) }
            var suffix = 0
            // The exclusive local rename checks the actual file identity on
            // case-insensitive volumes, including changes of capitalization.
            let caseOnly = !fs.remote && action.renames && name.caseInsensitiveCompare(n.name) == .orderedSame
            while try reserved.contains(target) || (!caseOnly && fs.stat(target) != nil) {
                try check()
                guard action.copies else { throw KError("目标已存在。请改名后重试，原文件未移动。\n" + target) }
                suffix += 1
                let ext = n.dir ? "" : (name as NSString).pathExtension
                let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
                let tag = suffix == 1 ? " 副本" : " 副本 \(suffix)"
                target = mergePath(folder, stem + tag + (ext.isEmpty ? "" : "." + ext))
            }
            try checkProtected(target)
            reserved.insert(target)
            return FileChange(item: n, destination: target)
        }
    }

    func run(_ fs: Store, notify: @escaping (String) -> Void = { _ in }) -> FileResult {
        var result = FileResult()
        var current = ""
        do {
            if let client = fs.client, !client.isConnected { throw KError("请重新连接远程目录") }
            let steps = try prepare(fs)
            for (index, step) in steps.enumerated() {
                current = step.item.path
                try check()
                try verify(step.item, fs)
                let prefix = action.verb + " \(index + 1)/\(steps.count)  ·  "
                let prior = result.deleted
                var deleted: Int64 = 0
                defer { result.deleted += deleted }
                let progress: (Int64) throws -> Void = { [self] value in
                    if action.removes { deleted = value } else { try check() }
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - lastUpdate >= 0.16 else { return }
                    lastUpdate = now
                    let detail = action.removes ? "已删除 \(prior + value) 项" : formatBytes(value)
                    notify(prefix + detail + "  ·  " + step.item.name)
                }
                if let destination = step.destination {
                    if action.copies {
                        if let client = fs.client {
                            try client.copyRemote(current, to: destination, progress: progress)
                        } else {
                            try fs.copyLocal(current, to: destination, progress: progress)
                        }
                    } else if !fs.remote {
                        try check()
                        try fs.renameLocal(current, to: destination)
                    } else {
                        guard try fs.stat(destination) == nil else { throw KError("目标已存在，未覆盖。") }
                        let sourceParent = parentOf(current)
                        let destParent = parentOf(destination)
                        guard try fs.resolve(sourceParent) == sourceParent, try fs.resolve(destParent) == destParent
                        else { throw KError("目标目录已改变，已停止移动。") }
                        try check()
                        // SFTP v3 RENAME never requests replacement of an existing target.
                        guard let client = fs.client else { throw KError("远程连接不可用") }
                        try client.rename(current, destination)
                    }
                } else if let client = fs.client {
                    let expected = RemoteEntry(
                        name: step.item.name, isDirectory: step.item.dir,
                        isLink: step.item.link, size: step.item.size, modified: step.item.modified)
                    try client.removeTree(current, expected: expected, beforeRemove: check, progress: progress)
                } else {
                    try check()
                    try fs.trashLocal(current)
                    deleted = 1
                    if ProcessInfo.processInfo.systemUptime - lastUpdate >= 0.16 {
                        lastUpdate = ProcessInfo.processInfo.systemUptime
                        notify("移到废纸篓 \(index + 1)/\(steps.count)  ·  " + step.item.name)
                    }
                }
                result.finished.append(step)
            }
        } catch {
            result.error = error.localizedDescription + (current.isEmpty ? "" : "\n" + current)
        }
        return result
    }
}
