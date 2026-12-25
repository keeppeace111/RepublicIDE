import Darwin
import Foundation

#if SFTP_TEST
    @main struct PTYTest {
        static func wait(_ label: String, _ seconds: Double = 4, until ok: () -> Bool) throws {
            let limit = Date().addingTimeInterval(seconds)
            while !ok() && Date() < limit {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.015))
            }
            if !ok() {
                throw NSError(
                    domain: "PTYTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out \(label)"])
            }
        }
        static func reject<T>(_ build: () throws -> T) {
            do {
                _ = try build()
                fatalError("Expected invalid argument rejection")
            } catch {}
        }
        static func main() {
            do { try test() } catch {
                print("FAIL", error.localizedDescription)
                exit(1)
            }
        }
        static func test() throws {
            let profile = SSHProfile(name: "fixture", host: "me@[::1]", user: "", port: 0, identity: "", folder: "")
            let flags = try SSHPTY.testArguments(profile, dir: nil)
            precondition(
                flags.contains("-tt") && flags.contains("-oStrictHostKeyChecking=ask") && !flags.contains("-p"))
            precondition(flags.suffix(4) == ["-l", "me", "--", "::1"])
            var other = profile
            other.host = "-oProxyCommand=bad"
            reject { try SSHPTY.testArguments(other, dir: nil) }
            other.host = "cluster-alias"
            other.user = "test"
            other.port = 2222
            let opts = try SSHPTY.testArguments(other, dir: "/data/path")
            precondition(opts.suffix(7).dropLast() == ["-l", "test", "-p", "2222", "--", "cluster-alias"])
            other.user = "test;echo"
            reject { try SSHPTY.testArguments(other, dir: nil) }
            reject { try SSHPTY.command(for: "broken\u{0}") }
            print("PASS SSH options and argument validation (no network)")

            let term = SSHPTY()
            defer { term.stop() }
            var log = Data()
            var ended: Int32?
            var mainThread = true
            term.onOutput = { bytes in
                mainThread = mainThread && Thread.isMainThread
                log.append(bytes)
            }
            term.onExit = { code in
                mainThread = mainThread && Thread.isMainThread
                ended = code
            }
            func seen(_ text: String) -> Bool { log.range(of: Data(text.utf8)) != nil }
            func send(_ line: String) { term.send(Data((line + "\n").utf8)) }
            try term.startTest(shell: "/bin/sh", arguments: ["-i"], columns: 91, rows: 27)
            precondition(term.isRunning)
            reject { try term.startTest(shell: "/bin/sh", arguments: ["-i"], columns: 91, rows: 27) }
            send("stty -echo; stty size; printf '%s%s\\n' hello -world")
            try wait("initial PTY input") { seen("hello-world") && seen("27 91") }
            print("PASS interactive input, output and initial tty dimensions")
            term.resize(columns: 108, rows: 33)
            send("stty size; printf '条目📦\\n'")
            try wait("resize and UTF-8") { seen("33 108") && seen("条目📦") }
            print("PASS resize and Unicode")
            send("printf 'WAITING\\n'; sleep 12")
            try wait("foreground job") { seen("WAITING") }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.16))
            term.send(Data([3]))
            send("printf 'INTERRUPTED\\n'")
            try wait("Ctrl-C") { seen("INTERRUPTED") }
            print("PASS Ctrl-C interrupts a foreground job")
            send("printf 'LAST-LINE\\n'; exit 17")
            try wait("exit") { ended != nil }
            precondition(ended == 17 && seen("LAST-LINE") && !term.isRunning)
            print("PASS last bytes, exit status, main-thread callbacks")
            log.removeAll()
            ended = nil
            let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
                ".build/pty-test-" + UUID().uuidString)
            let dir = root.appendingPathComponent("目录 \\' ; echo INJECTED; # $HOME $(uname) \"\\")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let cmd = try SSHPTY.command(for: dir.path)
            try term.startTest(shell: "/bin/sh", arguments: ["-c", cmd], columns: 81, rows: 25)
            send("pwd; exit")
            try wait("quoted path") { ended != nil }
            precondition(seen(dir.lastPathComponent) && ended == 0)
            print("PASS quoted remote path with Unicode, spaces, apostrophe and metacharacters")

            // Run only the command Gateway would receive. Its PATH contains just our
            // fixture, so even a missing fixture cannot fall back to real SSH.
            let fixture = root.appendingPathComponent("ssh")
            let script = #"""
                #!/bin/sh
                set -e
                [ -t 0 ] && [ -t 1 ] || exit 90
                while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done
                [ "$2" = node01 ] || exit 91
                shift 2
                /bin/stty -echo
                printf "node01 password: "
                IFS= read -r response
                /bin/stty echo
                [ "$response" = fixture-only ] || exit 255
                printf 'NODE_READY\n'
                if [ "$#" -eq 0 ]; then exec /bin/sh -i; fi
                [ "$#" -eq 1 ] || exit 92
                exec /bin/sh -c "$1"
                """#
            try script.write(to: fixture, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
            let gateway = SSHProfile(
                name: "Gateway", host: "gateway.invalid", user: "demo", port: 2222, identity: "", folder: "~")
            let node = gateway.forNode(SSHNode(name: "worker", host: "node01", nestedSSH: true))
            for success in [false, true] {
                log.removeAll()
                ended = nil
                let args = try SSHPTY.testArguments(node, dir: success ? dir.path : nil)
                let remote = args.last!
                precondition(args.dropLast().last == gateway.host && remote.hasPrefix("exec ssh "))
                let isolated = "cd \"$1\" || exit 93; PATH=.; export PATH; " + remote
                try term.startTest(
                    shell: "/bin/sh", arguments: ["-c", isolated, "gateway", root.path], columns: 91, rows: 27)
                try wait("node password prompt") { seen("node01 password: ") }
                let response = success ? "fixture-only" : "wrong-fixture"
                send(response)
                if success {
                    try wait("node authentication") { seen("NODE_READY") }
                    send("pwd; exit 23")
                }
                try wait("node exit") { ended != nil }
                precondition(!seen(response) && seen("NODE_READY") == success)
                precondition(success ? (ended == 23 && seen(dir.lastPathComponent)) : ended == 255)
            }
            print("PASS offline Gateway SSH, hidden prompt input, node directory and authentication failure")

            log.removeAll()
            ended = nil
            let stalled = GatewayAuthentication(node)
            stalled.testTimeout = 0.35
            var steps: [String] = []
            term.onStage = { steps.append($0) }
            try term.startTest(
                shell: "/bin/sh", arguments: ["-c", "echo '\(stalled.token) NODE'; exec sleep 6"], columns: 80,
                rows: 25, nodeLogin: stalled)
            try wait("Gateway can respond while the node hangs") { ended != nil }
            precondition(
                !term.isRunning && seen("超时") && !seen(stalled.token) && steps.first?.contains("网关已连接") == true)
            print("PASS stalled node emits a stage-specific timeout and releases the PTY")
            term.onStage = nil

            log.removeAll()
            ended = nil
            try term.startTest(
                shell: "/bin/sh", arguments: ["-c", "head -c 1048576 /dev/zero; printf 'DONE'"], columns: 80,
                rows: 25)
            try wait("output drain", 10) { ended != nil }
            precondition(log.count == 1_048_576 + 4 && seen("DONE") && ended == 0)
            print("PASS 1 MiB output pressure and drain")
            log.removeAll()
            ended = nil
            try term.startTest(
                shell: "/bin/sh", arguments: ["-c", "trap '' TERM HUP; printf STARTED; exec sleep 12"], columns: 80,
                rows: 24)
            try wait("shutdown fixture") { seen("STARTED") }
            term.stop()
            try wait("forced shutdown") { ended != nil }
            precondition(!term.isRunning && mainThread)
            print("PASS explicit shutdown and reap")
        }
    }
#endif
