import Darwin
import Foundation

// All operations below run on the local Store's existing serial queue.
// Directory descriptors keep a path stable while a copy is in progress.
private enum LocalIO {
    static let folderFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
    static let exclusive = UInt32(RENAME_EXCL)
    static func error(_ action: String, _ code: Int32 = errno) -> KError {
        switch code {
        case EEXIST, ENOTEMPTY: return KError("目标已存在，请换一个名称。")
        case EXDEV: return KError("无法跨磁盘直接移动。请先复制，确认副本完整后再将原件移到废纸篓。")
        case ELOOP, ENOTDIR: return KError("路径包含符号链接或无效目录，请进入实际目录后重试。")
        case EACCES, EPERM: return KError(action + "，请检查文件和目录的访问权限。")
        default: return KError(action + " · " + String(cString: strerror(code)))
        }
    }
    static func info(_ fd: Int32) throws -> Darwin.stat {
        var s = Darwin.stat()
        guard fstat(fd, &s) == 0 else { throw error("无法检查文件") }
        return s
    }
    static func inspect(_ parent: Int32, _ name: String) throws -> Darwin.stat? {
        var s = Darwin.stat()
        if fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) == 0 { return s }
        if errno == ENOENT { return nil }
        throw error("无法检查本地项目")
    }
    static func item(_ parent: Int32, _ name: String) throws -> Darwin.stat {
        guard let s = try inspect(parent, name) else { throw KError("本地项目已不存在，请刷新目录。") }
        return s
    }
    static func same(_ a: Darwin.stat, _ b: Darwin.stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode & S_IFMT == b.st_mode & S_IFMT
    }
    static func verify(_ before: Darwin.stat, _ after: Darwin.stat) throws {
        guard same(before, after), before.st_size == after.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
            before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
            before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        else { throw KError("操作期间文件发生变化，请刷新后重试。") }
    }

    // Stream every entry, including dotfiles. Opening "." gives readdir its
    // own cursor so a failure can be cleaned up using a fresh enumeration.
    static func each(_ folder: Int32, _ visit: (String) throws -> Void) throws {
        let fd = openat(folder, ".", folderFlags)
        guard fd >= 0 else { throw error("无法读取文件夹") }
        guard let dir = fdopendir(fd) else {
            let failure = error("无法打开文件夹")
            Darwin.close(fd)
            throw failure
        }
        defer { closedir(dir) }
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw error("读取目录失败") }
                return
            }
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(count), encoding: .utf8)
            }
            guard let name, !name.isEmpty, !name.utf8.contains(47), !name.utf8.contains(0) else {
                throw KError("文件夹包含无法读取的文件名。")
            }
            if name == "." || name == ".." { continue }
            try visit(name)
        }
    }

    /// Only used inside the private, newly-created copy workspace. Never used
    /// for the user's "remove" command. No symlink is followed during cleanup.
    static func cleanCopy(_ parent: Int32, _ name: String, depth: Int = 0) throws {
        guard depth <= 128 else { throw KError("临时副本层级异常。") }
        guard let old = try inspect(parent, name) else { return }
        if old.st_mode & S_IFMT == S_IFDIR {
            let fd = openat(parent, name, folderFlags)
            guard fd >= 0 else { throw error("无法打开临时文件夹") }
            defer { Darwin.close(fd) }
            guard same(old, try info(fd)) else { throw KError("临时文件夹已被替换。") }
            if old.st_mode & 0o700 != 0o700, fchmod(fd, 0o700) != 0 { throw error("无法清理临时目录") }
            try each(fd) { try cleanCopy(fd, $0, depth: depth + 1) }
            guard same(old, try item(parent, name)), unlinkat(parent, name, AT_REMOVEDIR) == 0 else {
                throw error("清理临时文件夹失败")
            }
        } else if unlinkat(parent, name, 0) != 0 {
            throw error("清理临时文件失败")
        }
    }
}

// The caller owns parent and closes it after every operation. Never normalize
// away ".." or a user-created symlink. Only macOS's standard root aliases are
// expanded, and then each component is opened relative to the previous one.
private struct LocalItem {
    let parent: Int32
    let name: String
    let path: String

    init(_ absolute: String, outside: Darwin.stat? = nil) throws {
        let raw = absolute.utf8
        guard raw.first == 47, !raw.contains(0), raw.count <= 65536 else { throw KError("请选择有效的本地绝对路径。") }
        var names = raw.dropFirst().split(separator: 47, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }
        guard !names.isEmpty, names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw KError("禁止操作根目录或含有空路径、.、.. 的路径。")
        }
        name = names.removeLast()
        if let first = names.first, ["tmp", "var", "etc"].contains(first) {
            let link = "/" + first
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == "private/" + first {
                names.insert("private", at: 0)
            }
        }
        path = absolute
        var current = Darwin.open("/", LocalIO.folderFlags)
        guard current >= 0 else { throw LocalIO.error("无法打开本地路径") }
        do {
            for component in names {
                let next = openat(current, component, LocalIO.folderFlags)
                guard next >= 0 else { throw LocalIO.error("无法打开上级文件夹") }
                Darwin.close(current)
                current = next
                // Compare volume and inode, including when APFS treats differently
                // cased or differently normalized strings as one directory.
                if let outside, LocalIO.same(outside, try LocalIO.info(current)) {
                    throw KError("目标不能位于源文件夹内部。")
                }
            }
            parent = current
        } catch {
            Darwin.close(current)
            throw error
        }
    }
    func recheck() throws {
        let live = try LocalItem(path)
        defer { Darwin.close(live.parent) }
        guard LocalIO.same(try LocalIO.info(parent), try LocalIO.info(live.parent)) else {
            throw KError("操作期间上级文件夹已变化，操作已停止。")
        }
    }
}

extension Store {
    #if SFTP_TEST
        // In test builds, even an omitted interceptor must never touch system Trash.
        static var testTrashLocal: ((URL) throws -> Void)?
    #endif

    func trashLocal(_ path: String) throws {
        guard !remote else { throw KError("请选择本地项目。") }
        let source = try LocalItem(path)
        defer { Darwin.close(source.parent) }
        let initial = try LocalIO.item(source.parent, source.name)
        // isDirectory is explicit so a link to a directory stays a leaf URL.
        let url = URL(fileURLWithPath: path, isDirectory: initial.st_mode & S_IFMT == S_IFDIR)
        try source.recheck()
        try LocalIO.verify(initial, LocalIO.item(source.parent, source.name))
        #if SFTP_TEST
            guard let hook = Store.testTrashLocal else { throw KError("测试模式未设置废纸篓拦截器。") }
            try hook(url)
        #else
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #endif
    }

    func renameLocal(_ source: String, to destination: String) throws {
        guard !remote else { throw KError("请选择本地项目。") }
        let from = try LocalItem(source)
        defer { Darwin.close(from.parent) }
        let old = try LocalIO.item(from.parent, from.name)
        let to = try LocalItem(destination, outside: old)
        defer { Darwin.close(to.parent) }
        if let existing = try LocalIO.inspect(to.parent, to.name) {
            // On a case-insensitive volume only the *same directory entry* is
            // allowed. A different hard link with a similar name is a conflict.
            guard LocalIO.same(existing, old),
                LocalIO.same(try LocalIO.info(from.parent), try LocalIO.info(to.parent)),
                from.name != to.name, from.name.caseInsensitiveCompare(to.name) == .orderedSame
            else {
                throw KError("目标已存在，请换一个名称。")
            }
            var hasSource = false
            try LocalIO.each(from.parent) { name in
                if name == from.name { hasSource = true }
                if name == to.name { throw KError("目标已存在，未覆盖。") }
            }
            guard hasSource else { throw KError("原文件名已变化，请刷新后重试。") }
        }
        try from.recheck()
        try to.recheck()
        try LocalIO.verify(old, LocalIO.item(from.parent, from.name))
        guard renameatx_np(from.parent, from.name, to.parent, to.name, LocalIO.exclusive) == 0 else {
            throw LocalIO.error("本地重命名或移动失败")
        }
    }

    func copyLocal(_ source: String, to destination: String, progress: @escaping (Int64) throws -> Void = { _ in })
        throws
    {
        guard !remote else { throw KError("请选择本地项目。") }
        let from = try LocalItem(source)
        defer { Darwin.close(from.parent) }
        let original = try LocalIO.item(from.parent, from.name)
        let to = try LocalItem(destination, outside: original)
        defer { Darwin.close(to.parent) }
        guard try LocalIO.inspect(to.parent, to.name) == nil else { throw KError("本地目标已存在，未覆盖。") }
        try progress(0)
        let tmp = ".kitedesk-" + UUID().uuidString + ".part"
        guard mkdirat(to.parent, tmp, 0o700) == 0 else { throw LocalIO.error("创建临时复制目录失败") }
        let stage = openat(to.parent, tmp, LocalIO.folderFlags)
        guard stage >= 0 else {
            let issue = LocalIO.error("打开临时复制目录失败")
            _ = unlinkat(to.parent, tmp, AT_REMOVEDIR)
            throw issue
        }
        defer {
            if let now = try? LocalIO.inspect(to.parent, tmp), let opened = try? LocalIO.info(stage),
                LocalIO.same(opened, now)
            {
                _ = unlinkat(to.parent, tmp, AT_REMOVEDIR)
            }
            Darwin.close(stage)
        }
        let stageInfo = try LocalIO.info(stage)
        var buffer = [UInt8](repeating: 0, count: 512 * 1024)
        var completed: Int64 = 0
        func copyFile(_ input: Int32, _ output: Int32, _ size: Int64) throws {
            var remaining = size
            while remaining > 0 {
                let length = min(buffer.count, Int(remaining))
                let n = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, length) }
                if n < 0 && errno == EINTR { continue }
                if n < 0 { throw LocalIO.error("读取本地文件失败") }
                guard n > 0 else { throw KError("复制期间源文件被截断。") }
                var sent = 0
                while sent < n {
                    let m = buffer.withUnsafeBytes {
                        Darwin.write(output, $0.baseAddress!.advanced(by: sent), n - sent)
                    }
                    if m < 0 && errno == EINTR { continue }
                    guard m > 0 else { throw LocalIO.error("写入本地副本失败") }
                    sent += m
                }
                remaining -= Int64(n)
                guard completed <= Int64.max - Int64(n) else { throw KError("文件总量过大。") }
                completed += Int64(n)
                try progress(completed)
            }
            if size == 0 { try progress(completed) }
        }

        func cloneItem(_ src: Int32, _ name: String, _ dst: Int32, _ target: String, _ depth: Int) throws {
            guard depth <= 128 else { throw KError("文件夹超过 128 层，已停止复制。") }
            let initial = try LocalIO.item(src, name)
            guard !LocalIO.same(initial, stageInfo) else { throw KError("目标不能位于源文件夹内部。") }
            let kind = initial.st_mode & S_IFMT
            guard kind != S_IFLNK else { throw KError("复制范围包含符号链接，已停止复制。") }
            let folder = kind == S_IFDIR
            guard folder || kind == S_IFREG else { throw KError("本地复制仅支持文件夹和普通文件。") }
            let input = openat(
                src, name, folder ? LocalIO.folderFlags : O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard input >= 0 else { throw LocalIO.error("打开源项目失败") }
            defer { Darwin.close(input) }
            try LocalIO.verify(initial, LocalIO.info(input))
            let output: Int32
            if folder {
                guard mkdirat(dst, target, 0o700) == 0 else { throw LocalIO.error("建立副本文件夹失败") }
                output = openat(dst, target, LocalIO.folderFlags)
            } else {
                output = openat(dst, target, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL, 0o600)
            }
            guard output >= 0 else { throw LocalIO.error("创建副本失败") }
            var closed = false
            defer { if !closed { Darwin.close(output) } }
            if folder {
                try LocalIO.each(input) { child in try cloneItem(input, child, output, child, depth + 1) }
                try progress(completed)
            } else {
                try copyFile(input, output, initial.st_size)
                guard try LocalIO.info(output).st_size == initial.st_size else { throw KError("副本长度异常。") }
            }
            try LocalIO.verify(initial, LocalIO.info(input))
            try LocalIO.verify(initial, LocalIO.item(src, name))
            // Keep quarantine information, ordinary extended attributes and
            // executable bits. Never propagate setuid or setgid privileges.
            guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_XATTR)) == 0 else {
                throw LocalIO.error("无法保留本地文件扩展属性")
            }
            let mode = initial.st_mode & 0o777
            guard fchmod(output, mode) == 0 else { throw LocalIO.error("无法保留本地文件权限") }
            var times = [initial.st_atimespec, initial.st_mtimespec]
            guard futimens(output, &times) == 0 else { throw LocalIO.error("无法保留本地文件时间") }
            let attrs = try LocalIO.info(output)
            guard LocalIO.same(attrs, try LocalIO.item(dst, target)) else { throw KError("副本路径在复制时被替换。") }
            closed = true
            guard Darwin.close(output) == 0 else { throw LocalIO.error("关闭本地副本失败") }
        }
        do {
            try LocalIO.verify(original, LocalIO.item(from.parent, from.name))
            try cloneItem(from.parent, from.name, stage, "payload", 0)
            let staged = try LocalIO.item(stage, "payload")
            try progress(completed)
            try from.recheck()
            try to.recheck()
            try LocalIO.verify(original, LocalIO.item(from.parent, from.name))
            try LocalIO.verify(staged, LocalIO.item(stage, "payload"))
            guard renameatx_np(stage, "payload", to.parent, to.name, LocalIO.exclusive) == 0 else {
                throw LocalIO.error("本地复制失败")
            }
        } catch {
            let primary = error
            do { try LocalIO.cleanCopy(stage, "payload") } catch {
                throw KError(primary.localizedDescription + " 临时副本未能清理，请检查目标文件夹中的 " + tmp)
            }
            throw primary
        }
    }
}
