// From RepublicIDE: ./swift-build.sh -D SFTP_TEST Sources/SFTP.swift Tests/SFTPTest.swift -o /tmp/RepublicIDESFTPTest && /tmp/RepublicIDESFTPTest
// Runs against the system's sftp-server via local pipes. No SSH account or network needed.
import Foundation

@main
enum SFTPTest {
    private enum Expected: Error { case cancel }
    static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temp.appendingPathComponent("remote server", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let c = SFTPClient(testRoot: root)
        defer { c.close() }
        let path = try c.connect()
        try check(path == c.realpath(root.path))
        let dir = path + "/端到端检查 [a b] $ % ' ;"
        try c.mkdir(dir)
        try check(c.stat(dir)?.isDirectory == true)
        try check(c.list(path).count == 1)
        let original = dir + "/测试 \n [*] .txt"
        let small = Data("简体中文 ☕️ \n\u{0}字节".utf8)
        try c.write(small, to: original, overwrite: false)
        try check(c.read(original, limit: small.count) == small)
        try mustFail { _ = try c.read(original, limit: small.count - 1) }
        try mustFail { try c.write(Data(), to: original, overwrite: false) }
        try check(c.read(original, limit: 512) == small)
        try c.write(Data(), to: original, overwrite: true)
        try check(c.read(original, limit: 0).isEmpty)
        let remote = dir + "/输出.bin"
        try c.rename(original, remote)
        try check(c.stat(original) == nil)
        let linked = dir + "/链接"
        try fm.createSymbolicLink(atPath: linked, withDestinationPath: remote)
        try check(c.stat(linked)?.isLink == true)
        try mustFail { try c.write(small, to: linked, overwrite: true) }
        try check(c.read(linked, limit: 0).isEmpty)
        try c.remove(linked, directory: false)
        let local = temp.appendingPathComponent("a.bin")
        let dest = temp.appendingPathComponent("b.bin")
        let data = Data((0..<(5 * 1024 * 1024 + 997)).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        try data.write(to: local)
        try mustFail {
            try c.upload(local, to: remote, overwrite: true) { sent, _ in if sent > 0 { throw Expected.cancel } }
        }
        try check(c.read(remote, limit: 0).isEmpty)
        try check(c.list(dir).count == 1)
        var sent: Int64 = -1
        try c.upload(local, to: remote, overwrite: true) { done, total in
            try check(done > sent && total == data.count)
            sent = done
        }
        try check(sent == data.count)
        try check(c.stat(remote)?.size == sent)
        try small.write(to: dest)
        try mustFail { try c.download(remote, to: dest, overwrite: false) { _, _ in } }
        try mustFail {
            try c.download(remote, to: dest, overwrite: true) { n, _ in if n > 0 { throw Expected.cancel } }
        }
        try check(Data(contentsOf: dest) == small)
        try c.download(remote, to: dest, overwrite: true) { _, _ in }
        try check(Data(contentsOf: dest) == data)
        try fm.removeItem(at: dest)
        try c.download(remote, to: dest, overwrite: false) { _, _ in }
        try check(Data(contentsOf: dest) == data)
        try check(fm.contentsOfDirectory(atPath: temp.path).count == 3)
        try remoteOperations(c, root: path, folder: dir, file: remote, data: data, small: small)
        try c.remove(remote, directory: false)
        try c.remove(dir, directory: true)
        try check(c.list(path).isEmpty)
        try check(c.isConnected)
        c.close()
        try check(!c.isConnected)
        try mustFail { _ = try c.list(path) }
        let invalid = SFTPClient(
            profile: SSHProfile(name: "", host: "-invalid", user: "", port: 0, identity: "", folder: ""))
        try mustFail { _ = try invalid.connect() }
        print(
            "PASS: SFTP v3 · directory and file operations, Unicode, binary round trip, links, overwrite, cancellation, cleanup, invalid host"
        )
    }

    private static func remoteOperations(
        _ c: SFTPClient, root: String, folder: String, file: String, data: Data, small: Data
    ) throws {
        let fm = FileManager.default
        let nested = folder + "/子目录"
        let hidden = nested + "/.隐藏 [*]\n文件"
        let copy = root + "/复制结果"
        let target = copy + "/输出.bin"
        let targetHidden = copy + "/子目录/.隐藏 [*]\n文件"
        try c.mkdir(nested)
        try c.write(small, to: hidden, overwrite: false)
        try c.mkdir(nested + "/empty")
        try c.write(Data(), to: nested + "/empty.file", overwrite: false)
        try mustFail { try c.copyRemote(folder, to: folder) }
        try mustFail { try c.copyRemote(folder, to: nested + "/循环") }
        try mustFail { try c.copyRemote(file, to: hidden) }
        try check(c.read(hidden, limit: 128) == small)
        for unsafe in [
            "", ".", "..", "/", "//", folder + "/", folder + "//test", folder + "/.", nested + "/..",
            nested + "/../x", folder + "/.\u{0}",
        ] {
            var reachedOperation = false
            try mustFail {
                try c.copyRemote(unsafe, to: copy) { _ in
                    reachedOperation = true
                    throw Expected.cancel
                }
            }
            try mustFail {
                try c.removeTree(
                    unsafe,
                    progress: { _ in
                        reachedOperation = true
                        throw Expected.cancel
                    })
            }
            try check(!reachedOperation)
        }
        try mustFail { try c.copyRemote(folder, to: copy) { n in if n > 0 { throw Expected.cancel } } }
        try check(c.list(root).count == 1)
        try mustFail { try c.removeTree(folder, progress: { _ in throw Expected.cancel }) }
        try check(c.stat(file)?.size == Int64(data.count))
        let native = c.testCanCopyData
        let before = c.testServerCopiedBytes
        var total: Int64 = -1
        try c.copyRemote(folder, to: copy) { n in
            try check(n >= total)
            total = n
        }
        try check(total == data.count + small.count)
        if native { try check(c.testServerCopiedBytes - before == total) }
        try check(Data(contentsOf: URL(fileURLWithPath: target)) == data)
        try check(c.read(targetHidden, limit: 128) == small)
        try check(c.list(copy + "/子目录/empty").isEmpty)
        try check(c.stat(copy + "/子目录/empty.file")?.size == 0)
        try mustFail { try c.copyRemote(folder, to: copy) }
        try check(c.stat(file)?.size == Int64(data.count))

        let alias = folder + "/outside"
        let link = nested + "/dangling"
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: copy)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: root + "/not-found")
        try mustFail { try c.removeTree(alias + "/输出.bin") }
        try mustFail { try c.copyRemote(alias + "/输出.bin", to: root + "/deny") }
        try mustFail { try c.copyRemote(file, to: alias + "/deny") }
        try mustFail { try c.copyRemote(alias, to: root + "/deny") }
        try mustFail { try c.copyRemote(folder, to: root + "/deny") }
        try check(c.list(root).count == 2)
        try c.removeTree(alias)
        try c.removeTree(link)
        try check(c.stat(alias) == nil && c.stat(link) == nil)
        try check(c.stat(target)?.size == Int64(data.count))
        let namedPipe = nested + "/named-pipe"
        guard mkfifo(namedPipe, 0o600) == 0 else { throw Expected.cancel }
        try mustFail { try c.copyRemote(folder, to: root + "/deny") }
        try check(c.list(root).count == 2)
        try c.remove(namedPipe, directory: false)

        let throwaway = root + "/fallback"
        c.disableCopyDataForTest()
        let streamed = c.testStreamedBytes
        try c.copyRemote(file, to: throwaway)
        try check(c.testStreamedBytes - streamed == data.count)
        try check(Data(contentsOf: URL(fileURLWithPath: throwaway)) == data)
        try c.removeTree(throwaway)
        try mustFail { try c.copyRemote(file, to: throwaway) { n in if n > 0 { throw Expected.cancel } } }
        try check(c.list(root).count == 2)
        // A competing destination created during the copy must remain intact.
        var raced = false
        try mustFail {
            try c.copyRemote(file, to: throwaway) { n in
                if !raced && n > 0 {
                    try small.write(to: URL(fileURLWithPath: throwaway))
                    raced = true
                }
            }
        }
        try check(raced && c.read(throwaway, limit: 128) == small)
        try c.removeTree(throwaway)
        // A cancellation after the last data packet can still prevent publication.
        var finalCallbacks = 0
        try mustFail {
            try c.copyRemote(hidden, to: throwaway) { count in
                if count == small.count {
                    finalCallbacks += 1
                    if finalCallbacks == 2 { throw Expected.cancel }
                }
            }
        }
        try check(finalCallbacks == 2 && c.list(root).count == 2 && c.stat(throwaway) == nil)
        try fm.createSymbolicLink(atPath: copy + "/link", withDestinationPath: folder)
        var items: Int64 = -1
        try c.removeTree(
            copy,
            progress: { n in
                try check(n == items + 1)
                items = n
            })
        try check(items == 7 && c.stat(copy) == nil)
        try check(c.stat(file)?.size == Int64(data.count))
        try check(c.read(hidden, limit: 128) == small)
        try mustFail { try c.removeTree(nested, progress: { n in if n == 1 { throw Expected.cancel } }) }
        try check(c.list(nested).count == 2)
        try c.removeTree(nested)
        try snapshotGuards(c, root: root, data: small)
        try check(c.list(root).count == 1 && c.list(folder).count == 1)
        print(
            "PASS: same-server copy-data=\(native), bounded fallback, nested/hidden copy, cancellation, race, link safety, recursive delete"
        )
    }

    private static func snapshotGuards(_ c: SFTPClient, root: String, data: Data) throws {
        let folder = root + "/selected"
        let marker = folder + "/must-stay"
        let fm = FileManager.default
        // An item that became a directory after selection must never be traversed.
        for link in [false, true] {
            if link {
                try fm.createSymbolicLink(atPath: folder, withDestinationPath: root)
            } else {
                try c.write(data, to: folder, overwrite: false)
            }
            guard let snapshot = try c.stat(folder) else { throw Expected.cancel }
            try c.remove(folder, directory: false)
            try c.mkdir(folder)
            try c.write(data, to: marker, overwrite: false)
            try mustFail { try c.removeTree(folder, expected: snapshot) }
            try check(c.read(marker, limit: 128) == data)
            try c.removeTree(folder)
        }

        try c.mkdir(folder)
        try c.write(data, to: marker, overwrite: false)
        guard let item = try c.stat(marker), let directory = try c.stat(folder) else { throw Expected.cancel }
        let wrongSize = RemoteEntry(
            name: item.name, isDirectory: false, isLink: false, size: item.size + 1, modified: item.modified)
        try mustFail { try c.removeTree(marker, expected: wrongSize) }
        for entry in [item, directory] {
            let old = RemoteEntry(
                name: entry.name, isDirectory: entry.isDirectory, isLink: false, size: entry.size,
                modified: Date(timeIntervalSince1970: 1))
            try mustFail { try c.removeTree(entry.isDirectory ? folder : marker, expected: old) }
        }
        try check(c.read(marker, limit: 128) == data)
        var calls = 0
        var counts = [Int64]()
        try mustFail {
            try c.removeTree(
                folder, expected: directory,
                beforeRemove: {
                    calls += 1
                    if calls == 2 { throw Expected.cancel }
                }, progress: { counts.append($0) })
        }
        try check(calls == 2 && counts == [0, 1] && c.list(folder).isEmpty)
        try c.removeTree(folder)

        // Replace the second READDIR entry with a directory after the first
        // unlink. This must not authorize new traversal based on its new type.
        try c.mkdir(folder)
        for name in ["a", "b"] { try c.write(data, to: folder + "/" + name, overwrite: false) }
        var protected = ""
        counts.removeAll()
        try mustFail {
            try c.removeTree(
                folder,
                progress: { count in
                    counts.append(count)
                    if count == 1 {
                        guard let child = try fm.contentsOfDirectory(atPath: folder).first else {
                            throw Expected.cancel
                        }
                        let path = folder + "/" + child
                        try fm.removeItem(atPath: path)
                        try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
                        protected = path + "/untouched"
                        try data.write(to: URL(fileURLWithPath: protected))
                    }
                })
        }
        try check(!protected.isEmpty && counts == [0, 1] && c.read(protected, limit: 128) == data)
        try c.removeTree(folder)
        print(
            "PASS: stale selection and child replacement guards, exact pre-delete cancellation accounting, pre-publish cancellation"
        )
    }
    private static func check(_ test: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        if try !test() { fatalError("SFTP test failed at line \(line)") }
    }
    private static func mustFail(_ task: () throws -> Void, line: UInt = #line) throws {
        do { try task() } catch { return }
        fatalError("Unexpected success at line \(line)")
    }
}
