import Foundation
import Darwin

/// One source per tab. A local file is borrowed directly. SFTP runs on the existing
/// Store queue, with a bounded read window and no full-file Data in the UI process.
final class PreviewSource {
    private static let maxRemote: Int64 = 512 * 1024 * 1024
    private let lock = NSLock()
    private var closed = false
    private var loading = false
    private var loaded: FileLease?

    /// Only our private remote copy is eligible for removal. In particular, never
    /// adopt a path supplied by a server as a local file or an owned cache path.
    private final class FileLease {
        let url: URL
        let ownedDirectory: URL?
        init(local: URL) {
            url = local
            ownedDirectory = nil
        }
        init(remoteExtension suffix: String) throws {
            let root = try PreviewSource.directory()
            let dir = root.appendingPathComponent("\(getpid())-\(UUID().uuidString)", isDirectory: true)
            guard mkdir(dir.path, 0o700) == 0 else { throw KError("无法创建临时预览目录") }
            ownedDirectory = dir
            let type = (1...8).contains(suffix.utf8.count) && suffix.utf8.allSatisfy { (97...122).contains($0) }
                ? suffix : "bin"
            url = dir.appendingPathComponent("content.\(type)")
        }
        deinit {
            if let dir = ownedDirectory {
                _ = unlink(url.path)
                _ = rmdir(dir.path)
            }
        }
    }

    #if SFTP_TEST
    static var testCacheDirectory: URL?
    #endif
    private static var cacheDirectory: URL {
        #if SFTP_TEST
        if let test = testCacheDirectory { return test }
        #endif
        return FileManager.default.temporaryDirectory.appendingPathComponent("KiteDesk-Preview-v1", isDirectory: true)
    }
    private static let cacheLock = NSLock()
    private static var swept = false
    private static func isPrivateDirectory(_ url: URL) -> Bool {
        var st = Darwin.stat()
        return lstat(url.path, &st) == 0 && st.st_uid == getuid()
            && st.st_mode & S_IFMT == S_IFDIR && st.st_mode & 0o077 == 0
    }
    private static func directory() throws -> URL {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let dir = cacheDirectory
        guard (mkdir(dir.path, 0o700) == 0 || errno == EEXIST), isPrivateDirectory(dir) else {
            throw KError("预览缓存目录不可用")
        }
        if !swept {
            swept = true
            sweep(dir)
        }
        return dir
    }

    // A forced quit can leave an incomplete SFTP window or a completed preview.
    // Leave live processes and unrecognized entries alone, including links.
    private static func sweep(_ root: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let parts = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, UUID(uuidString: String(parts[1])) != nil,
                Darwin.kill(pid, 0) == -1 && errno == ESRCH else { continue }
            let dir = root.appendingPathComponent(name, isDirectory: true)
            guard isPrivateDirectory(dir) else { continue }
            for item in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let content = item.hasPrefix("content.") && (9...16).contains(item.utf8.count)
                    && item.utf8.dropFirst(8).allSatisfy { (97...122).contains($0) }
                let partial = item.hasPrefix(".kitedesk-") && item.hasSuffix(".part")
                    && UUID(uuidString: String(item.dropFirst(10).dropLast(5))) != nil
                if content || partial {
                    var st = Darwin.stat()
                    let file = dir.appendingPathComponent(item)
                    if lstat(file.path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG { _ = unlink(file.path) }
                }
            }
            _ = rmdir(dir.path)
        }
    }

    private var active: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !closed
    }

    /// Call on the main queue. Progress and completion return on the main queue.
    /// Closing cancels at the next drained SFTP window, and suppresses callbacks.
    func load(
        _ path: String, store: Store,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        guard active else { return }
        if let file = loaded { completion(.success(file.url)); return }
        guard !loading else { return }
        loading = true
        store.load({ [weak self] fs -> FileLease in
            guard self?.active == true else { throw CancellationError() }
            guard let client = fs.client else {
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { throw KError("仅支持预览普通文件") }
                guard (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw KError("文件为空，无法预览") }
                guard FileManager.default.isReadableFile(atPath: path) else { throw KError("没有读取文件的权限") }
                return FileLease(local: URL(fileURLWithPath: path))
            }
            guard let before = try client.stat(path), !before.isDirectory, !before.isLink else {
                throw KError("远程预览文件不存在或并非普通文件")
            }
            guard before.size > 0 else { throw KError("文件为空，无法预览") }
            guard before.size <= Self.maxRemote else { throw KError("远程预览上限为 512 MiB，请使用文件传输") }
            let lease = try FileLease(remoteExtension: (path as NSString).pathExtension.lowercased())
            var lastProgress = -1.0
            try client.download(path, to: lease.url, overwrite: false) { done, total in
                guard self?.active == true else { throw CancellationError() }
                guard total == before.size else { throw KError("远程文件已变化，请重新打开") }
                let value = Double(done) / Double(total)
                if value - lastProgress >= 0.01 || done == total {
                    lastProgress = value
                    kdAsync { [weak self] in if self?.active == true { progress(value) } }
                }
            }
            guard self?.active == true else { throw CancellationError() }
            guard let after = try client.stat(path), !after.isDirectory, !after.isLink,
                after.size == before.size, after.modified == before.modified else {
                throw KError("预览期间远程文件已变化，请重新打开")
            }
            return lease
        }) { [weak self] result in
            guard let self, self.active else { return }
            self.loading = false
            if case .success(let source) = result { self.loaded = source }
            completion(result.map(\.url))
        }
    }
    func close() {
        lock.lock()
        closed = true
        lock.unlock()
        loaded = nil
    }
    deinit { close() }
}
