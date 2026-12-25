import Darwin
import Foundation

#if SFTP_TEST
    @main enum GatewayBridgeTest {
        struct Failure: Error { let message: String }
        static let fm = FileManager.default
        static let root = fm.temporaryDirectory.appendingPathComponent("KiteBridge-" + UUID().uuidString)
        static let bin = root.appendingPathComponent("bin")
        static let gateway = root.appendingPathComponent("Gateway")
        static let node = root.appendingPathComponent("node01")
        static let dummy = #"  shared? 海\+%$#  "#
        static let site = SSHProfile(
            name: "login", host: "gateway.invalid", user: "demo", port: 2244, identity: "", folder: "~", loginOnly: true)
        static let endpoint = site.forNode(
            SSHNode(name: "compute", host: "node01", user: "worker", port: 2203, nestedSSH: true))
        static let loginFailures: [String: (stderr: String, hint: String)] = [
            "dns": ("ssh: Could not resolve hostname node01: Name or service not known", "解析"),
            "denied": ("Permission denied (publickey,password).", "认证"),
            "timeout": ("ssh: connect to host node01 port 22: Connection timed out", "超时"),
            "refused": ("Connection refused", "拒绝"),
            "hostkey": ("Host key verification failed.", "指纹"),
        ]

        // The private PATH deliberately omits the real ssh executable. Only
        // the node branch can open the system's local SFTP subsystem.
        static let fake = #"""
            #!/bin/sh
            set -eu
            case " $* " in
                *" -M "*)
                    [ "$SSH_ASKPASS_REQUIRE" = force ] && [ -x "$SSH_ASKPASS" ] || exit 31
                    case " $* " in *" -l worker -p 2203 "*" -- node01 "*) ;; *) exit 32 ;; esac
                    printf '%s\n' "${SSH_ASKPASS%/*}" >"$ROOT/$MODE.trace"
                    if [ -n "$TEST_FAILURE" ]; then
                        printf '%s\n' "$TEST_FAILURE" >&2
                        exit 255
                    fi
                    accepted=$(SSH_ASKPASS_PROMPT=confirm "$SSH_ASKPASS" 'host key?')
                    [ "$accepted" = yes ] || exit 33
                    value=$("$SSH_ASKPASS" "worker@node01's password: ")
                    [ "$value" = '  shared? 海\+%$#  ' ] || exit 34
                    exit 0 ;;
                *" -O check "*) [ "$MODE" != stale ]; exit ;;
                *" -O exit "*) exit 0 ;;
            esac
            case " $* " in *" -oProxyCommand=false -oBatchMode=yes "*) ;; *) exit 35 ;; esac
            printf 'node' >"$ROOT/$MODE.enter"
            cd "$ROOT/node01"
            case " $* " in
                *" -T -s -- node01 sftp ") exec /usr/libexec/sftp-server ;;
                *" -T -- node01 exec python3 -I -u -c "*)
                    [ ! -t 0 ] && [ ! -t 1 ] || exit 39
                    while [ "$1" != -- ]; do shift; done
                    shift 2
                    [ "$#" = 1 ] || exit 40
                    exec /bin/sh -c "$1" ;;
                *" -tt -e none -- node01 "*)
                    [ -t 0 ] && [ -t 1 ] || exit 36
                    while [ "$1" != -- ]; do shift; done
                    shift 2
                    [ "$#" = 1 ] || exit 37
                    printf "kd-tty-ready\n"; exec /bin/sh -c "$1" ;;
            esac
            exit 38
            """#
        static func setup() throws {
            for d in [bin, gateway, node] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
            for tool in [
                "/bin/sh", "/bin/cat", "/bin/chmod", "/bin/rm", "/bin/rmdir", "/bin/stty", "/usr/bin/mktemp",
                "/usr/bin/mkfifo", "/usr/bin/od", "/usr/bin/tr", "/usr/bin/python3",
            ] {
                let path = URL(fileURLWithPath: tool)
                try fm.createSymbolicLink(
                    at: bin.appendingPathComponent(path.lastPathComponent), withDestinationURL: path)
            }
            let ssh = bin.appendingPathComponent("ssh")
            try fake.write(to: ssh, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
        }
        static func fixture(_ mode: String, directory: String? = nil) throws -> ([String], GatewayAuthentication) {
            let spec = try SSHLaunch(profile: endpoint, terminal: mode == "tty", terminalCommand: directory,
                                     indexing: mode == "index")
            let auth = spec.nodeLogin!
            auth.testAsk = { text, kind in
                precondition(loginFailures[mode] == nil, "Failed SSH master requested a credential")
                precondition(
                    kind == "confirm" && text == "host key?", "Unexpected fallback for a saved node password")
                return mode == "cancel" ? nil : Data("yes".utf8)
            }
            let program = spec.options.last!
            precondition(program.hasPrefix("exec sh -c ") && !program.contains(dummy))
            let line =
                "export ROOT=\"$1\" MODE=\"$2\" TEST_FAILURE=\"$3\" PATH=\"$1/bin\"; cd \"$ROOT/Gateway\" || exit 56; "
                + program
            return (["-c", line, "sh", root.path, mode, loginFailures[mode]?.stderr ?? ""], auth)
        }
        static func wait(_ label: String, until test: () -> Bool) throws {
            let until = Date().addingTimeInterval(5)
            while !test() && Date() < until {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            guard test() else { throw Failure(message: label) }
        }
        static func cleanupCheck(_ mode: String, entered: Bool) throws {
            let path = try String(contentsOf: root.appendingPathComponent(mode + ".trace"), encoding: .utf8)
                .trimmingCharacters(in: .newlines)
            precondition(path.hasPrefix("/tmp/kitedesk."))
            try wait("authentication workspace cleanup") { !fm.fileExists(atPath: path) }
            precondition(fm.fileExists(atPath: root.appendingPathComponent(mode + ".enter").path) == entered)
        }
        static func files(_ mode: String) throws {
            let (args, auth) = try fixture(mode)
            let client = SFTPClient(profile: endpoint)
            client.testNodeConnection(URL(fileURLWithPath: "/bin/sh"), args, auth)
            defer { client.close() }
            if mode != "sftp" {
                do {
                    _ = try client.connect()
                    fatalError("Unexpected file access after authentication failure")
                } catch {
                    precondition(!client.isConnected && !auth.ready)
                    if mode == "stale" { precondition(error.localizedDescription.contains("SSH 连接复用")) }
                    if let expected = loginFailures[mode] {
                        let description = error.localizedDescription
                        precondition(
                            description.contains(expected.hint), "Missing localized diagnostic for \(mode)")
                        precondition(!description.contains(expected.stderr) && !description.contains(dummy))
                    }
                }
                return
            }
            let base = try client.connect()
            let expected = try client.realpath(node.path)
            precondition(auth.ready && base == expected)
            let remote = base + "/子目录"
            try client.mkdir(remote)
            let file = remote + "/payload.bin"
            let source = root.appendingPathComponent("source")
            let result = root.appendingPathComponent("result")
            let (indexArgs, indexAuth) = try fixture("index")
            client.testIndexNode(URL(fileURLWithPath: "/bin/sh"), indexArgs, indexAuth)
            client.enableIndexTest(script: helper, cache: root)
            let info = try client.indexQuery(["keyword":dummy],cancelled:{false},progress:{_,_ in})
            precondition(info?["folder"] as? String == "node01" && indexAuth.ready)
            precondition(info?["keyword"] as? String == dummy)
            precondition(!indexArgs.joined().contains(dummy))
            let bytes = Data((0..<135001).map { UInt8(truncatingIfNeeded: $0) })
            try bytes.write(to: source)
            try client.upload(source, to: file, overwrite: false) { _, _ in }
            let listed = try client.list(remote)
            precondition(listed.first?.size == Int64(bytes.count))
            let local = try Data(contentsOf: node.appendingPathComponent("子目录/payload.bin"))
            let loginFiles = try fm.contentsOfDirectory(atPath: gateway.path)
            precondition(local == bytes && loginFiles.isEmpty)
            try client.download(file, to: result, overwrite: false) { _, _ in }
            let copy = try Data(contentsOf: result)
            precondition(copy == bytes)
        }
        static let helper = root.appendingPathComponent("模拟服务.py")
        static let service = #"""
            import json, sys, os, time
            def read(n):
                data = bytearray()
                while len(data) < n:
                    part = os.read(0,n-len(data))
                    if not part:
                        sys.exit(0)
                    data.extend(part)
                return data
            def reply(obj):
                data = json.dumps(obj).encode()
                sys.stdout.buffer.write(len(data).to_bytes(4, "big") + data)
            count = 0
            while True:
                h = read(4)
                request = json.loads(read(int.from_bytes(h,"big")))
                count += 1
                reply({"progress": 10, "size": 42})
                if request.get("fail"):
                    sys.stdout.buffer.write((2**21).to_bytes(4,"big"))
                    continue
                if request.get("wait"):
                    time.sleep(8)
                reply({"keyword":request.get("keyword"),"count":count,
                       "cache":os.environ.get("KITEDESK_INDEX_CACHE"),"folder":os.path.basename(os.getcwd())})
            """#
        static func transport() throws {
            let direct = SSHProfile(name: "direct", host: "d.invalid", user: "worker", port: 22, identity: "", folder: "~")
            let via = site.forNode(SSHNode(name: "jump", host: "c.invalid", user: "worker"))
            for p in [direct, via] {
                let opts = try SSHLaunch(profile:p,terminal:false,indexing:true).options
                precondition(opts[0] == "-T" && !opts.contains("-s") && opts.dropLast().last == p.host)
                precondition(opts.last!.hasPrefix("exec python3 -I -u -c "))
                precondition(opts.contains(where: { $0.hasPrefix("-oProxyCommand=") }) == (p == via))
            }
            precondition((try? SSHLaunch(profile:site,terminal:false,indexing:true)) == nil)
            let client = SFTPClient(testRoot: node)
            defer {client.close()}
            _ = try client.connect()
            let unavailable = try client.indexQuery([:],cancelled:{false},progress:{_,_ in})
            precondition(unavailable == nil)
            client.enableIndexTest(script:helper,cache:root)
            var events = 0
            let keyword = String(repeating: "a/中文 ' + $;\\\n", count: 7000)
            for i in 1...2 {
                let r = try client.indexQuery(["keyword":keyword],cancelled:{false}) { done,total in
                    precondition(done == 10 && total == 42)
                    events += 1
                }
                precondition(r?["cache"] as? String == root.path && r?["keyword"] as? String == keyword)
                precondition(r?["count"] as? Int == i && events == i)
            }
            let began = Date()
            do {
                _ = try client.indexQuery(["wait":true],cancelled:{Date().timeIntervalSince(began)>0.2},
                                          progress:{_,_ in})
                throw Failure(message:"Ignored cancellation")
            } catch {
                precondition(error.localizedDescription == "已取消" && Date().timeIntervalSince(began)<2)
            }
            let resumed = try client.indexQuery([:],cancelled:{false},progress:{_,_ in})
            precondition(resumed?["count"] as? Int == 1)
            let invalid = try client.indexQuery(["fail":true],cancelled:{false},progress:{_,_ in})
            precondition(invalid == nil && client.isConnected)
            _ = try client.list(node.path)
            print("PASS offline index transport, framing, progress, cancellation, restart, SFTP isolation and route restrictions")
        }
        static func terminal() throws {
            let dir = node.appendingPathComponent("目录 \\ ' $HOME ; #")
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let command = try SSHPTY.command(for: dir.path)
            let (args, auth) = try fixture("tty", directory: command)
            let term = SSHPTY()
            defer { term.stop() }
            var log = Data()
            var code: Int32?
            term.onOutput = { log.append($0) }
            term.onExit = { code = $0 }
            try term.startTest(shell: "/bin/sh", arguments: args, columns: 80, rows: 24, nodeLogin: auth)
            try wait("interactive node ready") { code != nil || log.range(of: Data("kd-tty-ready".utf8)) != nil }
            guard code == nil else {
                throw Failure(message: "Node terminal failed " + String(decoding: log, as: UTF8.self))
            }
            term.resize(columns: 152, rows: 32)
            term.send(Data("stty size; pwd; exit 23\n".utf8))
            try wait("interactive node exit") { code != nil }
            let text = String(decoding: log, as: UTF8.self)
            precondition(code == 23 && text.contains(dir.lastPathComponent) && !text.contains(dummy))
            precondition(text.contains("32 152"))
        }
        static func main() throws {
            alarm(30)
            setbuf(stdout, nil)
            defer { try? fm.removeItem(at: root) }
            try setup()
            try service.write(to: helper, atomically: true, encoding: .utf8)
            try transport()
            try SSHPasswords.save(dummy, for: endpoint)
            for mode in ["sftp", "stale", "cancel", "tty"] + loginFailures.keys.sorted() {
                if mode == "tty" { try terminal() } else { try files(mode) }
                try cleanupCheck(mode, entered: mode == "sftp" || mode == "tty")
                if mode == "sftp" {
                    try cleanupCheck("index", entered:true)
                    print("PASS offline Gateway index executes on compute node with credentials and search terms isolated")
                }
                print("PASS offline Gateway bridge \(mode), credential isolation and cleanup")
            }
        }
    }
#endif
