// Uses OpenSSH's local sftp-server via pipes, no SSH account or network.
import Foundation
import Darwin

#if SFTP_TEST
@main
private enum PreviewSourceTest {
    static func check(_ condition: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
        if try !condition() { throw KError("PreviewSourceTest failed at line \(line)") }
    }
    static func wait(_ condition: () -> Bool) throws {
        let limit = Date().addingTimeInterval(10)
        while !condition() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        if !condition() { throw KError("Timed out waiting for preview source") }
    }
    static func acquire(_ source: PreviewSource, _ path: String, _ store: Store) throws -> URL {
        var result: Result<URL, Error>?, events: [Double] = []
        var wrongThread = false
        source.load(path, store: store) { fraction in
            if !Thread.isMainThread { wrongThread = true }
            events.append(fraction)
        } completion: { output in
            if !Thread.isMainThread { wrongThread = true }
            result = output
        }
        try wait { result != nil }
        try check(!wrongThread)
        let file = try result!.get()
        if store.remote {
            try check(events.first == 0 && events.last == 1 && events == events.sorted() && events.count <= 102)
        }
        return file
    }
    static func rejected(_ path: String, store: Store) throws {
        let owner = PreviewSource()
        defer { owner.close() }
        do {
            _ = try acquire(owner, path, store)
        } catch {
            if error.localizedDescription.contains("PreviewSourceTest") || error.localizedDescription.contains("Timed out") {
                throw error
            }
            return
        }
        throw KError("Unexpected preview success for \(path)")
    }
    static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temp.appendingPathComponent("模拟服务器", isDirectory: true)
        let cache = temp.appendingPathComponent("缓存", isDirectory: true)
        PreviewSource.testCacheDirectory = cache
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let input = root.appendingPathComponent("图 表 1 #é.PDF")
        let data = Data(repeating: 0xa5, count: 3 * 1024 * 1024 + 71)
        try data.write(to: input)
        let local = Store()
        let borrowed = PreviewSource()
        let direct = try acquire(borrowed, input.path, local)
        try check(direct.path == input.path)
        borrowed.close()
        try check(Data(contentsOf: input) == data && !fm.fileExists(atPath: cache.path))
        print("PASS borrowed local Unicode filename, no text size limit or temporary copy")

        try check(mkdir(cache.path, 0o700) == 0)
        func leftover(_ pid: pid_t) throws -> URL {
            let dir = cache.appendingPathComponent("\(pid)-\(UUID().uuidString)", isDirectory: true)
            try check(mkdir(dir.path, 0o700) == 0)
            try Data([0]).write(to: dir.appendingPathComponent("content.svg"))
            try Data([0]).write(to: dir.appendingPathComponent(".kitedesk-\(UUID().uuidString).part"))
            return dir
        }
        let stale = try leftover(999999999), active = try leftover(getpid())
        let untouched = cache.appendingPathComponent("keep")
        try Data([1]).write(to: untouched)
        let server = SFTPClient(testRoot: root)
        defer { server.close() }
        let base = try server.connect()
        let path = base + "/" + input.lastPathComponent
        let remote = Store(server)
        let first = PreviewSource(), second = PreviewSource()
        let file = try acquire(first, path, remote)
        let other = try acquire(second, path, remote)
        try check(file != other && file.lastPathComponent == "content.pdf")
        try check(Data(contentsOf: file) == data)
        var st = Darwin.stat()
        try check(lstat(file.path, &st) == 0 && st.st_mode & 0o077 == 0)
        try check(lstat(file.deletingLastPathComponent().path, &st) == 0 && st.st_mode & 0o077 == 0)
        try check(!fm.fileExists(atPath: stale.path) && fm.fileExists(atPath: active.path))
        try check(fm.fileExists(atPath: untouched.path))
        first.close()
        first.close()
        try check(!fm.fileExists(atPath: file.path) && fm.fileExists(atPath: other.path))
        second.close()
        try check(!fm.fileExists(atPath: other.path))
        print("PASS real SFTP, private per-tab previews, main-thread progress, stale and close cleanup")

        var completed = false, closed = false, drained = false
        let cancelled = PreviewSource()
        cancelled.load(path, store: remote) { _ in
            closed = true
            cancelled.close()
        } completion: { _ in completed = true }
        remote.queue.async { kdAsync { drained = true } }
        try wait { drained }
        try check(closed && !completed)
        try check(fm.contentsOfDirectory(atPath: cache.path).count == 2)
        let link = root.appendingPathComponent("link.svg")
        try fm.createSymbolicLink(at: link, withDestinationURL: input)
        let empty = root.appendingPathComponent("empty.png")
        try Data().write(to: empty)
        let oversized = root.appendingPathComponent("large.jpg")
        try Data().write(to: oversized)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: 512 * 1024 * 1024 + 1)
        try handle.close()
        for url in [link, root, empty, oversized, root.appendingPathComponent("missing.tif")] {
            try rejected(url.path, store: remote)
        }
        try rejected(link.path, store: local)
        let retry = PreviewSource()
        let retryFile = try acquire(retry, path, remote)
        try check(Data(contentsOf: retryFile) == data)
        retry.close()
        try check(fm.contentsOfDirectory(atPath: cache.path).count == 2 && Data(contentsOf: input) == data)
        print("PASS cancelled preview, 512 MiB remote gate, special files, session reuse and cleanup")
    }
}
#endif
