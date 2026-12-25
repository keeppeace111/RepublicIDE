// Compile with -D SFTP_TEST to completely replace the system Keychain with
// volatile fake data. These tests do not connect to any SSH server.
import Foundation

#if SFTP_TEST
    @main
    enum SSHProfileTest {
        enum Failure: Error { case assertion(Int) }
        static func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
            if try !condition() { throw Failure.assertion(line) }
        }
        static func reject(_ op: () throws -> Void, line: Int = #line) throws {
            do { try op() } catch { return }
            throw Failure.assertion(line)
        }
        static let incoming = "fixture node credential"
        static let gateway = "fixture login credential"
        static let nodePrompt = "worker@compute01.invalid's password: "
        static let gatePrompt = "admin@login.invalid's password: "
        static let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        static func query(_ helper: String, _ prompt: String, expected: String?, mode: String? = nil) throws {
            let p = Process()
            let pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: helper)
            p.standardOutput = pipe
            p.arguments = [prompt]
            var env = ProcessInfo.processInfo.environment
            env["SSH_ASKPASS_PROMPT"] = mode
            p.environment = env
            try p.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if let expected = expected {
                try check(p.terminationStatus == 0 && bytes == Data((expected + "\n").utf8))
            } else {
                try check(p.terminationStatus != 0 && bytes.isEmpty)
            }
        }
        static func role(_ helper: String, _ command: String) throws {
            if command == "hop" {
                try query(helper, nodePrompt, expected: nil)
                try query(helper, gatePrompt, expected: gateway)
                try query(helper, gatePrompt, expected: nil)
            } else {
                let jump = Process()
                jump.executableURL = binary
                jump.arguments = ["hop", helper]
                try jump.run()
                jump.waitUntilExit()
                try check(jump.terminationStatus == 0)
                try query(helper, gatePrompt, expected: nil)
                try query(helper, "Password:", expected: nil)
                try query(helper, nodePrompt, expected: nil, mode: "confirm")
                try query(helper, nodePrompt, expected: command == "shared" ? gateway : incoming)
                try query(helper, nodePrompt, expected: nil)
            }
        }
        static func brokerTest(_ profile: SSHProfile, _ helper: String, _ shared: Bool) throws {
            guard let broker = SSHPasswordBroker(profile, helper: helper) else { throw Failure.assertion(#line) }
            defer { withExtendedLifetime(broker) {} }
            broker.testSSH = binary.path
            let child = Process()
            child.executableURL = binary
            child.arguments = [shared ? "shared" : "target", helper]
            var env = ProcessInfo.processInfo.environment
            env["KITEDESK_AUTH_PIPE"] = broker.path
            child.environment = env
            try child.run()
            broker.activate(pid: child.processIdentifier)
            child.waitUntilExit()
            try check(child.terminationStatus == 0)
        }

        static func gatewayTest() throws {
            // Profiles written before 0.6 have only the viaHost flag.
            let legacy = #"""
                {"name":"Cluster","host":"192.0.2.10","user":"demo","port":2222,"folder":"/gateway/only",
                 "nodes":[{"name":"old","host":"node01","user":"","port":0,"identity":"","folder":"",
                 "viaHost":true,"sharePassword":false,"id":"old1"}]}
                """#
            var site = try JSONDecoder().decode(SSHProfile.self, from: Data(legacy.utf8))
            let old = site.forNode(site.nodes[0])
            try check(!old.viaGateway && !old.jumpIdentity.isEmpty)
            try SSHPasswords.save(gateway, for: site)
            try SSHPasswords.save(incoming, for: old)
            let node = SSHNode(name: "nested", host: "node01", nestedSSH: true)
            site.nodes.append(node)
            let copy = try JSONDecoder().decode(SSHProfile.self, from: JSONEncoder().encode(site))
            try check(copy == site && copy.isLoginOnly && copy.sftpNodes == site.nodes)
            try reject { _ = try SSHLaunch(profile: copy, terminal: false) }
            let target = copy.forNode(copy.nodes[1])
            try check(target.viaGateway && target.folder.isEmpty && target.user.isEmpty)
            try check(!SSHPasswords.account(for: target).isEmpty && !SSHPasswords.has(target))
            try check(target.jumpIdentity != old.jumpIdentity && !target.isLoginOnly)
            try check(SSHPasswords.has(site) && SSHPasswords.has(old))
            let file = try SSHLaunch(profile: target, terminal: false)
            try check(file.options.first == "-T" && !file.options.contains("-s"))
            try check(file.options.dropLast().last == site.host && file.nodeLogin != nil)
            try check(file.options.last!.contains(file.nodeLogin!.token))
            try check(file.options.last!.contains("'sftp' 'node01'") && !file.options.last!.contains("/gateway/only"))
            let options = try SSHPTY.testArguments(target, dir: nil)
            let inner = options.last!
            try check(options.dropLast().suffix(6) == ["-l", "demo", "-p", "2222", "--", "192.0.2.10"])
            try check(!options.contains { $0.contains("ProxyCommand") || $0 == "-W" })
            try check(inner.hasPrefix("exec ssh -tt ") && inner.hasSuffix(" -- 'node01'"))
            try check(!inner.contains(" -l ") && !inner.contains(" -p ") && !inner.contains("/gateway/only"))
            try check(!options.contains { $0.contains(incoming) || $0.contains(gateway) })

            // Parse both hops with OpenSSH in configuration-only mode. The
            // shell parses only the fixture's arguments; it never runs SSH.
            func config(_ arguments: [String]) throws -> String {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                process.arguments = ["-F", "/dev/null", "-G"] + arguments
                process.standardOutput = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                try check(process.terminationStatus == 0)
                return String(decoding: data, as: UTF8.self)
            }
            let outer = try config(options)
            try check(
                outer.contains("hostname 192.0.2.10") && outer.contains("user demo\n")
                    && outer.contains("port 2222\n"))
            var custom = node
            custom.user = "worker"
            custom.port = 2205
            custom.identity = "/unused/on/mac"
            let resolved = site.forNode(custom)
            try check(!SSHPasswords.has(resolved) && resolved.identity.isEmpty)
            let args = try SSHPTY.testArguments(resolved, dir: nil)
            let remote = args.last!
            try check(remote.hasPrefix("exec ssh ") && !remote.contains(custom.identity))
            let parse = Process()
            let output = Pipe()
            parse.executableURL = URL(fileURLWithPath: "/bin/sh")
            parse.arguments = ["-c", "printf '%s\\0' " + remote.dropFirst("exec ssh ".count)]
            parse.standardOutput = output
            try parse.run()
            let words = output.fileHandleForReading.readDataToEndOfFile().split(separator: 0)
            parse.waitUntilExit()
            try check(parse.terminationStatus == 0)
            let parsed = try config(words.map { String(decoding: $0, as: UTF8.self) })
            try check(
                parsed.contains("hostname node01\n") && parsed.contains("user worker\n")
                    && parsed.contains("port 2205\n"))
            try SSHPasswords.save(incoming, for: target)
            try check(!SSHPasswords.has(resolved))
            var another = site
            another.host = "192.0.2.11"
            try check(!SSHPasswords.has(another.forNode(node)))
            let auto = try SSHLaunch(profile: target, terminal: true)
            try check(
                auto.nodeLogin != nil && auto.options.first == "-tt" && auto.options.last!.contains("'tty' 'node01'"))
            let manual = try SSHLaunch(profile: target, terminal: true, manualNode: true)
            try check(manual.nodeLogin == nil && manual.options.last!.hasPrefix("exec ssh -tt "))
            try check(manual.options.last!.hasSuffix(" -- 'node01'") && SSHPasswords.has(target))
            print("PASS manual node retry with saved credentials stays on Gateway and keeps saved settings")
            var common = node
            common.sharePassword = true
            let shared = site.forNode(common)
            try check(SSHPasswords.account(for: shared) == SSHPasswords.account(for: site))
            for (profile, expected) in [(target, incoming), (shared, gateway)] {
                for terminal in [false, true] {
                    let launch = try SSHLaunch(profile: profile, terminal: terminal)
                    try check(!launch.options.contains { $0.contains(incoming) || $0.contains(gateway) })
                    try check(!launch.environment.values.contains { $0.contains(incoming) || $0.contains(gateway) })
                    let auth = launch.nodeLogin!
                    var replies = [String]()
                    func send(_ bytes: Data) { replies.append(String(decoding: bytes, as: UTF8.self)) }
                    func prompt(_ text: String, _ mode: String = "normal") -> String {
                        let encoded = text.utf8.map { String(format: "%02x", $0) }.joined()
                        return auth.token + " ASK " + mode + " " + encoded + "\r\n"
                    }
                    let request = prompt("demo@node01's password: ")
                    let fake = request.replacingOccurrences(of: auth.token, with: "wrong-token")
                    let ignored = try auth.feed(Data(("Password:\n" + fake).utf8), send: send)
                    try check(replies.isEmpty && ignored.count > 0)
                    auth.testAsk = { _, _ in Data("manual".utf8) }
                    for query in [
                        prompt("demo@node01's password: ", "confirm"), prompt("demo@node02's password: "),
                        prompt("Verification code:"), request, request,
                    ] {
                        for byte in query.utf8 {
                            try check(try auth.feed(Data([byte]), send: send).isEmpty)
                        }
                    }
                    try check(
                        replies == ["+manual\n", "+manual\n", "+manual\n", "+" + expected + "\n", "+manual\n"])
                    let after = Data(("shell\n" + request).utf8)
                    let first = try auth.feed(Data((auth.token + " READY\r\n").utf8) + after, send: send)
                    try check(first == after && auth.ready && replies.count == 5)
                    try check(try auth.feed(after, send: send) == after && replies.count == 5)
                }
            }
            let refused = GatewayAuthentication(target)
            try reject {
                _ = try refused.feed(Data((refused.token + " ASK normal zz\n").utf8)) { _ in fatalError() }
            }
            try SSHPasswords.delete(for: target)
            try check(SSHPasswords.has(old) && SSHPasswords.has(site))
            for bad in ["", "-p", "node;date", "node01\nwhoami", "a'b", "$(whoami)", site.host] {
                var invalid = node
                invalid.host = bad
                invalid.port = site.port
                try reject { _ = try SSHPTY.testArguments(site.forNode(invalid), dir: nil) }
            }
            custom.user = "worker;date"
            try reject { _ = try SSHPTY.testArguments(site.forNode(custom), dir: nil) }
            try SSHPasswords.delete(for: site)
            try SSHPasswords.delete(for: old)
            print(
                "PASS: login-only Gateway, node SFTP, first-use checks, saved/shared one-shot password and binary boundary"
            )
        }

        static func main() throws {
            let args = CommandLine.arguments
            if args.count == 3 {
                try role(args[2], args[1])
                return
            }
            try gatewayTest()
            let old =
                #"{"name":"Group","host":"login.invalid","user":"admin","port":2222,"folder":"/home/admin","identity":""}"#
            var profile = try JSONDecoder().decode(SSHProfile.self, from: Data(old.utf8))
            try check(profile.nodes.isEmpty)
            let first = SSHNode(name: "node", host: "compute01.invalid", user: "worker", port: 2244)
            let second = SSHNode(name: "node2", host: "compute02.invalid", viaHost: false, sharePassword: true)
            profile.nodes = [first, second]
            let node = profile.forNode(first)
            let direct = profile.forNode(second)
            try check(node.folder == profile.folder && direct.user == profile.user)
            try check(!node.jumpIdentity.isEmpty && direct.jumpIdentity.isEmpty)
            try SSHPasswords.save(gateway, for: profile)
            try check(SSHPasswords.has(direct))
            try check(!SSHPasswords.has(node))
            try SSHPasswords.save(incoming, for: node)
            try check(SSHPasswords.has(node))
            let encoded = try JSONEncoder().encode(profile)
            try check(!String(decoding: encoded, as: UTF8.self).contains("credential"))
            try check(try JSONDecoder().decode(SSHProfile.self, from: encoded) == profile)
            try reject { try SSHPasswords.delete(for: direct) }
            try reject { try SSHPasswords.save("invalid\n", for: profile) }
            var renamed = profile
            renamed.name = "new"
            try check(SSHPasswords.has(renamed))
            renamed.host = "login2.invalid"
            try check(!SSHPasswords.has(renamed))
            try check(!SSHPasswords.has(renamed.forNode(first)))
            renamed = profile
            renamed.port += 1
            try check(!SSHPasswords.has(renamed))
            renamed = profile
            renamed.user = "new-admin"
            try check(!SSHPasswords.has(renamed))
            renamed.user = ""
            try reject { try SSHPasswords.save(gateway, for: renamed) }
            var reroute = first
            reroute.viaHost = false
            try check(!SSHPasswords.has(profile.forNode(reroute)))
            print("PASS: legacy JSON, multiple nodes, credential scope, no secret in profiles")
            var route = SSHPasswordRoute(node)
            for question in [
                "Password:", "(worker@compute01.invalid) Password:", "Enter passphrase for key: ",
                "ssh@compute01.invalid's password: ", "worker@compute01.invalid's password: \n",
                "worker@compute01.invalid.bad's password: ", gatePrompt,
            ] {
                try check(route.claim(prompt: question, jump: false) == nil)
            }
            try check(route.claim(prompt: nodePrompt, jump: true) == nil)
            try check(route.claim(prompt: nodePrompt, jump: false) == SSHPasswords.account(for: node))
            try check(route.claim(prompt: gatePrompt, jump: true) == SSHPasswords.account(for: profile))
            try check(route.claim(prompt: nodePrompt, jump: false) == nil)
            try check(route.claim(prompt: gatePrompt, jump: true) == nil)
            var sharedNode = first
            sharedNode.sharePassword = true
            let shared = profile.forNode(sharedNode)
            try check(SSHPasswords.account(for: shared) == SSHPasswords.account(for: profile))
            print("PASS: exact prompt discrimination, distinct login and node, one-shot fallback")
            for terminal in [false, true] {
                let launch = try SSHLaunch(profile: node, terminal: terminal)
                let options = launch.options
                try check(options.contains("compute01.invalid"))
                try check(options.contains("worker"))
                try check(options.contains("2244"))
                try check(
                    options.contains(where: {
                        $0.hasPrefix("-oProxyCommand=") && $0.contains("login.invalid")
                            && $0.contains("2222") && $0.contains("admin") && $0.contains("-W")
                    }))
                for secret in [incoming, gateway] {
                    try check(!options.contains(where: { $0.contains(secret) }))
                    try check(!launch.environment.values.contains(where: { $0.contains(secret) }))
                }
                let directPlan = try SSHLaunch(profile: direct, terminal: terminal)
                try check(!directPlan.options.contains(where: { $0.hasPrefix("-oProxyCommand=") }))
                if terminal { try check(SSHPTY.testArguments(node, dir: nil) == options) }
                // -G expands configuration only. -F /dev/null avoids all user configuration.
                let checker = Process()
                let pipe = Pipe()
                checker.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                checker.arguments = ["-F", "/dev/null", "-G"] + options
                checker.standardOutput = pipe
                try checker.run()
                let parsed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                checker.waitUntilExit()
                try check(checker.terminationStatus == 0 && parsed.contains("proxycommand /usr/bin/ssh"))
                try check(parsed.contains("port 2244") && parsed.contains("user worker"))
            }
            for invalid in ["-oBad", "host;date", "$(command)", "name\nhost"] {
                var p = profile
                p.host = invalid
                try reject { _ = try SSHLaunch(profile: p.forNode(first), terminal: true) }
            }
            print("PASS: direct and jump SSH/SFTP config parsing without network, argument safety")
            if args.count == 2 {
                let helper = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath().path
                try brokerTest(node, helper, false)
                try brokerTest(shared, helper, true)
                print(
                    "PASS: private local pipe + helper process, role validation, independent and shared secrets")
            }
            try SSHPasswords.delete(for: node)
            try SSHPasswords.delete(for: profile)
            try check(!SSHPasswords.has(node) && !SSHPasswords.has(profile))
        }
    }
#endif
