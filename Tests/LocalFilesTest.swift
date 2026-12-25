// Build only with -D SFTP_TEST. Trash operations are intercepted by a private
// test directory or fail without touching the system Trash.
import Darwin
import Foundation

#if SFTP_TEST
    @main
    enum LocalFilesTest {
        enum Stop: Error { case cancelled, assertion(Int) }
        static func check(_ value: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
            if try !value() { throw Stop.assertion(line) }
        }
        static func reject(_ op: () throws -> Void, _ line: Int = #line) throws {
            do { try op() } catch { return }
            throw Stop.assertion(line)
        }
        static func main() throws {
            do { try run() } catch {
                print("FAIL", error.localizedDescription, String(describing: error))
                exit(1)
            }
        }
        static func run() throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            defer {
                try? fm.removeItem(at: root)
                Store.testTrashLocal = nil
            }
            let source = root.appendingPathComponent("项目 A")
            let sub = source.appendingPathComponent("子目录")
            let dest = root.appendingPathComponent("副本")
            let payload = sub.appendingPathComponent("a 🍙.bin")
            let script = source.appendingPathComponent("go.sh")
            let hidden = sub.appendingPathComponent(".hidden")
            let store = Store()
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            try fm.createDirectory(at: sub.appendingPathComponent("空目录"), withIntermediateDirectories: false)
            try Data().write(to: hidden)
            let small = Data("#!/bin/sh\n".utf8)
            let binary = Data((0..<(2 * 1024 * 1024 + 721)).map { UInt8(truncatingIfNeeded: $0 &* 17) })
            try binary.write(to: payload)
            try small.write(to: script)
            try check(chmod(script.path, 0o751) == 0)
            func cleaned() throws {
                try check(fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".kitedesk-") })
            }
            try reject { try store.copyLocal(source.path, to: source.path) }
            try reject { try store.copyLocal(source.path, to: sub.appendingPathComponent("loop").path) }
            try reject { try store.renameLocal(source.path, to: sub.appendingPathComponent("loop").path) }
            try reject { try store.copyLocal(script.path, to: payload.path) }
            try reject { try store.renameLocal(script.path, to: payload.path) }
            try check(Data(contentsOf: payload) == binary && Data(contentsOf: script) == small)
            let insensitive = fm.fileExists(atPath: root.appendingPathComponent("项目 a").path)
            if insensitive {
                let alternate = root.appendingPathComponent("项目 a")
                try reject { try store.copyLocal(source.path, to: alternate.appendingPathComponent("nested").path) }
                try reject { try store.copyLocal(script.path, to: source.appendingPathComponent("GO.SH").path) }
            }
            try reject {
                try store.copyLocal(source.path, to: dest.path) { n in if n > 0 { throw Stop.cancelled } }
            }
            try check(!fm.fileExists(atPath: dest.path))
            try cleaned()
            var total: Int64 = -1
            try store.copyLocal(source.path, to: dest.path) { n in
                try check(n >= total)
                total = n
            }
            try check(total == binary.count + small.count)
            try check(Data(contentsOf: dest.appendingPathComponent("子目录/a 🍙.bin")) == binary)
            try check(Data(contentsOf: dest.appendingPathComponent("子目录/.hidden")).isEmpty)
            try check(fm.contentsOfDirectory(atPath: dest.appendingPathComponent("子目录/空目录").path).isEmpty)
            let clonedScript = dest.appendingPathComponent("go.sh")
            var executable = Darwin.stat()
            try check(lstat(clonedScript.path, &executable) == 0 && executable.st_mode & 0o777 == 0o751)
            let renamed = dest.appendingPathComponent("GO.sh")
            try store.renameLocal(clonedScript.path, to: renamed.path)
            try check(fm.contentsOfDirectory(atPath: dest.path).contains("GO.sh"))
            let moved = root.appendingPathComponent("moved.sh")
            try store.renameLocal(renamed.path, to: moved.path)
            try check(Data(contentsOf: moved) == small)
            print(
                "PASS: chunked recursive local copy, empty/hidden/executable files, case-only rename (case-insensitive volume \(insensitive)), move and cancellation"
            )
            let race = root.appendingPathComponent("race")
            var created = false
            try reject {
                try store.copyLocal(payload.path, to: race.path) { n in
                    if n > 0 && !created {
                        try small.write(to: race)
                        created = true
                    }
                }
            }
            try check(created && Data(contentsOf: race) == small)
            try cleaned()
            let link = source.appendingPathComponent("link")
            try fm.createSymbolicLink(at: link, withDestinationURL: dest)
            let blocked = root.appendingPathComponent("blocked")
            try reject { try store.copyLocal(link.path, to: blocked.path) }
            try reject { try store.copyLocal(source.path, to: blocked.path) }
            try reject { try store.copyLocal(script.path, to: link.appendingPathComponent("blocked").path) }
            try reject { try store.copyLocal(link.appendingPathComponent("子目录/.hidden").path, to: blocked.path) }
            try reject { try store.renameLocal(link.appendingPathComponent("子目录/.hidden").path, to: blocked.path) }
            try reject { try store.trashLocal(link.appendingPathComponent("子目录/.hidden").path) }
            let pipe = sub.appendingPathComponent("fifo")
            try check(mkfifo(pipe.path, 0o600) == 0)
            try reject { try store.copyLocal(pipe.path, to: blocked.path) }
            try cleaned()
            print("PASS: destination race, symlink and FIFO refusal, no residual temporary copies")

            // No registered test interceptor means trashLocal must fail closed.
            try reject { try store.trashLocal(moved.path) }
            try check(Data(contentsOf: moved) == small)
            var calls = 0
            Store.testTrashLocal = { _ in
                calls += 1
                throw Stop.cancelled
            }
            try reject { try store.trashLocal(moved.path) }
            try check(calls == 1 && Data(contentsOf: moved) == small)
            for path in ["/", "", root.path + "/..", root.path + "/./x", root.path + "//x", root.path + "/\u{0}"] {
                try reject { try store.trashLocal(path) }
            }
            try check(calls == 1)
            let fake = root.appendingPathComponent("isolated")
            try fm.createDirectory(at: fake, withIntermediateDirectories: false)
            Store.testTrashLocal = { url in
                calls += 1
                try fm.moveItem(at: url, to: fake.appendingPathComponent(url.lastPathComponent))
            }
            try store.trashLocal(link.path)
            try check(fm.destinationOfSymbolicLink(atPath: fake.appendingPathComponent("link").path) == dest.path)
            try check(fm.fileExists(atPath: dest.path))
            try store.trashLocal(moved.path)
            try store.trashLocal(dest.path)
            try check(calls == 4 && !fm.fileExists(atPath: dest.path))
            try check(Data(contentsOf: fake.appendingPathComponent("副本/子目录/a 🍙.bin")) == binary)
            try check(Data(contentsOf: fake.appendingPathComponent("moved.sh")) == small)
            print("PASS: fail-closed trash hook, file/folder/link moved only to the isolated fixture")
        }
    }
#endif
