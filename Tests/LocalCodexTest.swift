import Darwin
import Foundation

@main struct LocalCodexTest {
    // Every command reads only the adjacent fixture directory. No real CLI,
    // browser, account files or network connection are involved.
    private static let script = #"""
        #!/bin/sh
        set -eu
        root=${0%/*}
        mode=$(/bin/cat "$root/mode")
        case "$1" in
          login)
            if [ "${2-}" = status ]; then
              echo status >> "$root/trace"
              case "$mode" in
                out) echo 'Not logged in' >&2; exit 1 ;;
                key) echo 'Logged in using an API key - fixture' >&2 ;;
                error) echo 'CLI unavailable' >&2; exit 2 ;;
                *) echo 'Logged in using ChatGPT' >&2 ;;
              esac
            else
              [ "$#" = 1 ] || exit 80
              echo login >> "$root/trace"
              if [ "$mode" != key ]; then echo chat > "$root/mode"; fi
              echo 'Successfully logged in' >&2
            fi ;;
          exec)
            echo exec >> "$root/trace"
            printf '%s\n' "$@" > "$root/args"
            /bin/cat > "$root/input"
            case "$mode" in
              slow) echo "$$" > "$root/pid"; exec /bin/sleep 8 ;;
              large) exec /bin/cat "$root/response" ;;
              quota) echo 'You have reached your usage limit' >&2; exit 1 ;;
              *) echo 'fixture diagnostic' >&2; echo '已读取示例文件。' ;;
            esac ;;
          *) exit 81 ;;
        esac
        """#

    private static func wait(_ label: String, until ready: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        if !ready() { throw KitAIFailure("Timeout: " + label) }
    }

    private static func run<T>(_ label: String, _ start: (@escaping (T) -> Void) throws -> KitAIJob) throws -> T {
        var received: T?
        var returned = false
        let job = try start { value in
            precondition(Thread.isMainThread && returned && received == nil, label)
            received = value
        }
        returned = true
        return try withExtendedLifetime(job) {
            try wait(label) { received != nil }
            return received!
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("RepublicIDE 假 CLI " + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func file(_ name: String) -> URL { root.appendingPathComponent(name) }
        func read(_ name: String) throws -> String { try String(contentsOf: file(name), encoding: .utf8) }
        func mode(_ value: String) throws {
            try Data(value.utf8).write(to: file("mode"))
            try Data().write(to: file("trace"))
        }
        func checkTrace(_ expected: String) throws {
            let actual = try read("trace").split(separator: "\n").joined(separator: " ")
            precondition(actual == expected, "Expected \(expected), got \(actual)")
        }

        let executable = file("codex")
        let missing = LocalCodex(path: executable.path)
        precondition(missing.executable == nil)
        let absent = try run("missing", missing.status)
        precondition(absent == .missing)
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let cli = LocalCodex(path: executable.path)
        guard cli.executable?.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path else {
            throw KitAIFailure("Refusing to run a CLI outside the fixture")
        }
        let states: [(String, CodexStatus)] = [
            ("out", .signedOut), ("key", .apiKey), ("chat", .signedIn), ("error", .unavailable),
        ]
        for (name, expected) in states {
            try mode(name)
            let status = try run(name, cli.status)
            precondition(status == expected, name)
            try checkTrace("status")
        }
        print("PASS missing, signed out, API key, ChatGPT and unavailable Codex states")

        try mode("key")
        let unverified = try run("login without ChatGPT", cli.login)
        if case .success = unverified { fatalError("Login did not verify the account type") }
        try checkTrace("login status")
        try mode("out")
        try run("login", cli.login).get()
        try checkTrace("login status")
        print("PASS login verifies ChatGPT status after the CLI succeeds")

        let question = "解释下列脚本及参数"
        func send(_ question: String) throws -> Result<String, Error> {
            try run("send") { done in
                try cli.send(
                    history: [KitAIExchange(prompt: "上次提问", reply: "历史回复")], question: question,
                    attachment: ("/private/path/示例.py", "print('附件正文')"), complete: done)
            }
        }
        for state in ["out", "key", "error"] {
            try mode(state)
            if case .success = try send(question) { fatalError("Unexpected reply for " + state) }
            try checkTrace("status")
        }
        try mode("chat")
        let reply = try send(question).get()
        precondition(reply == "已读取示例文件。")
        try checkTrace("status exec")
        let args = try read("args").components(separatedBy: "\n").filter { !$0.isEmpty }
        precondition(args.first == "exec" && args.last == "-")
        for flag in ["--ephemeral", "--ignore-user-config", "--skip-git-repo-check"] {
            precondition(args.contains(flag), flag)
        }
        precondition(zip(args, args.dropFirst()).contains { $0.0 == "--sandbox" && $0.1 == "read-only" })
        let input = try read("input")
        for part in [question, "上次提问", "历史回复", "示例.py", "附件正文"] {
            precondition(input.contains(part) && !args.joined().contains(part), part)
        }
        precondition(input.contains("{") && input.contains("content") && !input.contains("/private/path/"))
        print("PASS only ChatGPT runs read-only ephemeral exec with history and attachment on stdin")

        try mode("quota")
        if case .success = try send(question) { fatalError("CLI failure returned as a reply") }
        try mode("large")
        try Data(repeating: 65, count: 160 * 1024).write(to: file("response"))
        let preview = try send(question).get()
        precondition(preview.hasPrefix("AAAA") && preview.utf8.count < 160 * 1024 && preview.last != "A")
        try Data(repeating: 65, count: 1024 * 1024 + 1).write(to: file("response"))
        if case .success = try send(question) { fatalError("Reply exceeded the hard limit") }
        print("PASS CLI errors, display truncation and 1 MiB reply limit")

        try mode("slow")
        let job = try cli.send(history: [], question: question, attachment: nil) { _ in
            fatalError("Cancelled request delivered a callback")
        }
        var pid: pid_t?
        try wait("slow CLI started") {
            pid = (try? read("pid")).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return pid != nil
        }
        job.cancel()
        try wait("cancelled CLI exited") { kill(pid!, 0) == -1 && errno == ESRCH }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        try checkTrace("status exec")
        print("PASS cancellation stops the child and suppresses callbacks")
    }
}
