// ./swift-build.sh -D SFTP_TEST Sources/SFTP.swift Tests/ResumeTest.swift -o .build/tests/ResumeTest
// This fixture always uses system sftp-server via local pipes, never user data or SSH.
import Foundation

@main
enum ResumeTest {
    private enum Stop: Error { case pause, assertion(Int) }

    private static func check(_ value: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
        if try !value() { throw Stop.assertion(line) }
    }

    private static func fails(_ task: () throws -> Void, _ line: Int = #line) throws {
        do { try task() } catch { return }
        throw Stop.assertion(line)
    }

    static func main() throws {
        let fm = FileManager.default
        // Run one transfer in a separate client process and exit directly from
        // its progress callback, bypassing all close handlers and Swift defers.
        let args = CommandLine.arguments
        if args.count == 5, args[1] == "--interrupt", let id = UUID(uuidString: args[3]) {
            let dir = URL(fileURLWithPath: args[2], isDirectory: true)
            let c = SFTPClient(testRoot: dir.appendingPathComponent("remote", isDirectory: true))
            let file = try c.connect() + "/远端.bin"
            func die(_ n: Int64, _: Int64) { if n > 0 { _exit(23) } }
            if args[4] == "up" {
                try c.upload(
                    dir.appendingPathComponent("local/源 文件.bin"), to: file, overwrite: true, resumeID: id,
                    progress: die)
            } else {
                try c.download(
                    file, to: dir.appendingPathComponent("local/输出.bin"), overwrite: true, resumeID: id,
                    progress: die)
            }
            throw Stop.assertion(#line)
        }
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("remote", isDirectory: true)
        let local = base.appendingPathComponent("local", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let key = UUID()
        var client = SFTPClient(testRoot: root)
        defer { client.close() }
        let canonical = try client.connect()
        func reconnect() throws {
            client.close()
            client = SFTPClient(testRoot: root)
            try check(client.connect() == canonical)
        }
        func parts(_ directory: URL) throws -> [URL] {
            try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
                $0.lastPathComponent.hasPrefix(".kitedesk-") && $0.pathExtension == "part"
            }
        }
        func appendJunk(_ file: URL) throws {
            let f = try FileHandle(forWritingTo: file)
            defer { try? f.close() }
            try f.seekToEnd()
            try f.write(contentsOf: Data(repeating: 0x7f, count: 4777))
        }
        let whole = Data((0..<(3 * 1024 * 1024 + 451)).map { UInt8(truncatingIfNeeded: ($0 &* 13) ^ ($0 >> 16)) })
        let old = Data("preserve existing".utf8)
        let up = local.appendingPathComponent("源 文件.bin")
        let down = local.appendingPathComponent("输出.bin")
        let dest = root.appendingPathComponent("远端.bin")
        let remote = canonical + "/远端.bin"
        try whole.write(to: up)
        try old.write(to: dest)
        try old.write(to: down)
        var first: Int64?
        let half: Int64 = 1_048_576
        func record(_ n: Int64, _: Int64) { if first == nil { first = n } }
        func interrupt(_ n: Int64, _: Int64) throws {
            if n >= half {
                client.close()
                throw Stop.pause
            }
        }
        func pause(_ n: Int64, _: Int64) throws { if n > 0 { throw Stop.pause } }
        func upload(_ callback: (Int64, Int64) throws -> Void) throws {
            first = nil
            try client.upload(up, to: remote, overwrite: true, resumeID: key, progress: callback)
        }
        func download(_ callback: (Int64, Int64) throws -> Void) throws {
            first = nil
            try client.download(remote, to: down, overwrite: true, resumeID: key, progress: callback)
        }

        // Confirmed bytes survive a dead SSH process. Neither the old destination
        // nor a simulated unacknowledged suffix is ever published.
        try fails { try upload(interrupt) }
        try reconnect()
        try check(Data(contentsOf: dest) == old)
        try check(parts(root).count == 1)
        let payload = try parts(root)[0]
        try check(Data(contentsOf: payload) == whole.prefix(Int(half)))
        try appendJunk(payload)
        try upload(record)
        try check(first == half)
        try check(Data(contentsOf: dest) == whole)
        try check(parts(root).isEmpty)
        try fails { try download(interrupt) }
        try reconnect()
        try check(Data(contentsOf: down) == old)
        try check(parts(local).count == 1)
        try appendJunk(parts(local)[0])
        try download(record)
        try check(first == half)
        try check(Data(contentsOf: down) == whole)
        try check(parts(local).isEmpty)
        print(
            "PASS: forced disconnect, reconnect, confirmed offset \(half) in both directions, rollback & byte equality"
        )

        // Pause at a normal callback and resume a partial with no extra suffix.
        try fails { try upload(pause) }
        try reconnect()
        try upload(record)
        try check(first == 524288)
        try fails { try download(pause) }
        try reconnect()
        try download(record)
        try check(first == 524288)
        try check(Data(contentsOf: down) == whole)

        for direction in ["up", "down"] {
            let worker = Process()
            worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            worker.arguments = ["--interrupt", base.path, key.uuidString, direction]
            try worker.run()
            worker.waitUntilExit()
            try check(worker.terminationStatus == 23)
            try reconnect()
            if direction == "up" { try upload(record) } else { try download(record) }
            try check(first == 524288)
        }
        try check(Data(contentsOf: down) == whole)
        print("PASS: distinct client process exited without cleanup, both directions resumed at byte 524288")

        // Same-size replacement, including preserved SFTP second-resolution mtime.
        var changed = whole
        changed[0] ^= 0xff
        changed[changed.count - 1] ^= 0x4a
        try fails { try upload(pause) }
        try changed.write(to: up, options: .atomic)
        try upload(record)
        try check(first == 0)
        try check(Data(contentsOf: dest) == changed)
        try fails { try download(pause) }
        let time = try fm.attributesOfItem(atPath: dest.path)[.modificationDate]!
        try whole.write(to: dest)
        try fm.setAttributes([.modificationDate: time], ofItemAtPath: dest.path)
        try download(record)
        try check(first == 0)
        try check(Data(contentsOf: down) == whole)
        print("PASS: same-size source replacements and preserved remote modification time")

        // Payload damage or missing partial must not generate a mixed file.
        try fails { try upload(pause) }
        let damaged = try parts(root)[0]
        let wrong = try FileHandle(forWritingTo: damaged)
        try wrong.seek(toOffset: 524287)
        try wrong.write(contentsOf: Data([changed[524287] ^ 1]))
        try wrong.close()
        try upload(record)
        try check(first == 0)
        try check(Data(contentsOf: dest) == changed)
        try fails { try download(pause) }
        try fm.removeItem(at: parts(local)[0])
        try download(record)
        try check(first == 0)
        try check(Data(contentsOf: down) == changed)

        // Nested items share a job id, but must never share the same partial.
        let second = remote + ".alt"
        try fails { try upload(pause) }
        try fails { try client.upload(up, to: second, overwrite: false, resumeID: key, progress: pause) }
        try check(parts(root).count == 2)
        try client.discardUpload(up, to: second, resumeID: key)
        try check(parts(root).count == 1)
        try client.discardUpload(up, to: remote, resumeID: key)
        try check(parts(root).isEmpty)
        try fails { try download(pause) }
        let alternate = local.appendingPathComponent("其他.bin")
        try fails { try client.download(remote, to: alternate, overwrite: false, resumeID: key, progress: pause) }
        try check(parts(local).count == 2)
        try client.discardDownload(remote, to: alternate, resumeID: key)
        try check(parts(local).count == 1)
        try client.discardDownload(remote, to: down, resumeID: key)
        try check(parts(local).isEmpty)
        print("PASS: damaged or missing payloads, scope separation, explicit discard")

        try fails { try upload(pause) }
        let bait = try parts(root)[0]
        try fm.removeItem(at: bait)
        try fm.createSymbolicLink(at: bait, withDestinationURL: dest)
        try fails { try upload(record) }
        try fails { try client.discardUpload(up, to: remote, resumeID: key) }
        try check(Data(contentsOf: dest) == changed)
        try fm.removeItem(at: bait)
        try client.discardUpload(up, to: remote, resumeID: key)
        try fails { try download(pause) }
        let other = try parts(local)[0]
        try fm.removeItem(at: other)
        try fm.createSymbolicLink(at: other, withDestinationURL: up)
        try fails { try download(record) }
        try fails { try client.discardDownload(remote, to: down, resumeID: key) }
        try check(Data(contentsOf: up) == changed)
        try fm.removeItem(at: other)
        try client.discardDownload(remote, to: down, resumeID: key)

        let short = Data(whole.prefix(177777))
        try short.write(to: up)
        try fails { try upload(pause) }
        try reconnect()
        try upload(record)
        try check(first == 44445)
        try fails { try download(pause) }
        try reconnect()
        try download(record)
        try check(first == 44445)
        try check(Data(contentsOf: down) == short)
        try Data().write(to: up)
        try upload(record)
        try download(record)
        try check(Data(contentsOf: down).isEmpty)
        try check(parts(root).isEmpty)
        try check(parts(local).isEmpty)
        let journal = base.appendingPathComponent("KiteDesk-Test-Resume")
        if fm.fileExists(atPath: journal.path) { try check(fm.contentsOfDirectory(atPath: journal.path).isEmpty) }
        print("PASS: symlink refusal, resumable 177777-byte files, empty files and checkpoint cleanup")
    }
}
