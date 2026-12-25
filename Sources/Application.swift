import AppKit

extension Desk {
    func loadExample(_ custom: String? = nil, reveal: Bool = false) {
        do {
            let app =
                try custom.map { URL(fileURLWithPath: $0) }
                ?? kdFM.url(
                    for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
                ).appendingPathComponent("KiteDesk", isDirectory: true)
            let base = app.appendingPathComponent("ExampleProject", isDirectory: true)
            let demoFiles = [
                "scripts/summary.py": """
                from pathlib import Path
                import csv
                from statistics import mean

                ROOT = Path(__file__).resolve().parents[1]
                DATA = ROOT / "data" / "requests.csv"


                def summarize(source: Path) -> dict:
                    # 按服务统计平均响应时间（毫秒）
                    groups = {}
                    with source.open(encoding="utf-8") as file:
                        for row in csv.DictReader(file):
                            service = row["service"]
                            value = float(row["value"])
                            groups.setdefault(service, []).append(value)

                    return {k: mean(v) for k, v in groups.items()}


                if __name__ == "__main__":
                    for service, avg in summarize(DATA).items():
                        print(f"{service}  {avg:.2f}")

                """,
                "scripts/plot.R": """
                data <- read.csv("data/requests.csv")
                boxplot(value ~ service, data = data, col = "#83B4FF")

                """,
                "scripts/run.sh": "#!/bin/sh\nset -eu\ncd \"$(dirname \"$0\")/..\"\npython3 scripts/summary.py\n",
                "data/requests.csv": "service,day,value\nWeb,1,4.3\nAPI,1,5.8\nWeb,2,4.8\nAPI,2,5.9\n",
                "data/services.tsv": "service\tgroup\nWeb\tA\nAPI\tB\n",
                "README.md":
                    "# ExampleProject\n\nRepublicIDE 示例项目。服务请求记录均为虚构数据。\n\n双击下方文件可打开编辑。按 ⇧⌘O 切换到自己的目录，⇧⌘K 连接服务器。\n\n从项目目录运行 python3 scripts/summary.py 可按服务计算平均响应时间。\n",
            ]
            if !kdFM.fileExists(atPath: base.path) {
                for d in ["data", "scripts", "results"] {
                    try kdFM.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true)
                }
                for (name, body) in demoFiles {
                    try Data(body.utf8).write(to: base.appendingPathComponent(name), options: .withoutOverwriting)
                }
            }
            openFolder(base.path, sample: true, reveal: reveal)
            showEditor()
            let file = base.appendingPathComponent("scripts/summary.py")
            if kdFM.fileExists(atPath: file.path) { tabs.open(file.path, store: local) }
        } catch { report(error.localizedDescription) }
    }
    func launch() {
        if let last = UserDefaults.standard.string(forKey: "projectPath"), kdFM.isReadableFile(atPath: last) {
            openFolder(last, reveal: false)
        } else {
            loadExample()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func installMenu() {
        let bar = workMenu()
        func menu(_ title: String) -> NSMenu {
            let m = workMenu(title)
            let item = NSMenuItem()
            item.submenu = m
            bar.addItem(item)
            return m
        }
        func item(_ m: NSMenu, _ text: String, _ key: String, _ shift: Bool = false, _ run: @escaping () -> Void) {
            let i = MenuCommand(text, key, run)
            i.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
            m.addItem(i)
        }
        func std(
            _ m: NSMenu, _ title: String, _ key: String, _ action: String,
            _ flags: NSEvent.ModifierFlags = [.command]
        ) {
            let i = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
            i.keyEquivalentModifierMask = flags
            m.addItem(i)
        }
        let app = menu("RepublicIDE")
        std(app, "关于 RepublicIDE", "", "orderFrontStandardAboutPanel:")
        app.addItem(.separator())
        item(app, "设置…", ",") { self.settings() }
        item(app, "服务器与节点…", "") { self.serverSettings() }
        item(app, "AI 账号与模型…", "") { self.ai.showSettings() }
        app.addItem(.separator())
        std(app, "隐藏 RepublicIDE", "h", "hide:")
        std(app, "退出 RepublicIDE", "q", "terminate:")
        let files = menu("文件")
        item(files, "新建文件…", "n") {
            if let focused = self.allBrowsers.first(where: { self.window.firstResponder === $0.table }) {
                self.fileCommand(.newFile, in: focused)
            } else {
                self.create(self.project, false)
            }
        }
        item(files, "打开文件…", "o") { self.chooseFile() }
        item(files, "打开目录…", "o", true) { self.chooseFolder() }
        item(files, "连接服务器…", "k", true) { self.serverMenu() }
        files.addItem(.separator())
        item(files, "保存", "s") { self.tabs.save() }
        item(files, "另存为本地副本…", "s", true) { self.tabs.saveCopy() }
        item(files, "关闭标签页", "w") {
            if self.bottom.terminal.focused, let t = self.bottom.terminal.selected {
                self.bottom.terminal.close(t)
            } else if self.surface != .editor {
                self.showEditor()
            } else if let b = self.tabs.current {
                self.tabs.close(b)
            } else {
                self.window.performClose(nil)
            }
        }
        let edit = menu("编辑")
        std(edit, "撤销", "z", "undo:")
        std(edit, "重做", "z", "redo:", [.command, .shift])
        edit.addItem(.separator())
        for (t, k, a) in [
            ("剪切", "x", "cut:"), ("复制", "c", "copy:"), ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
        ] { std(edit, t, k, a) }
        edit.addItem(.separator())
        item(edit, "查找", "f") {
            if self.transferShown {
                self.showFilter()
            } else if self.surface == .editor {
                if let preview = self.tabs.current?.preview { preview.showFind() }
                else { self.tabs.current?.editor.showFind() }
            }
        }
        item(edit, "下一个匹配项", "g") {
            if let preview = self.tabs.current?.preview { preview.search(backwards: false) }
            else { self.tabs.current?.editor.findNext(false) }
        }
        item(edit, "上一个匹配项", "g", true) {
            if let preview = self.tabs.current?.preview { preview.search(backwards: true) }
            else { self.tabs.current?.editor.findNext(true) }
        }
        item(edit, "查找与替换", "f", true) {
            self.showEditor()
            if self.tabs.current?.preview == nil { self.tabs.current?.editor.showReplace() }
        }
        item(edit, "跳转到行…", "l") {
            if let pager = self.tabs.current?.pager { self.showEditor(); pager.goToLine(); return }
            if let line = Int(inputText("跳转到行") ?? "") {
                self.showEditor()
                if self.tabs.current?.preview == nil { self.tabs.current?.editor.jump(line: line) }
            }
        }
        let view = menu("视图")
        item(view, "显示编辑器", "0") { self.showEditor() }
        item(view, "显示或隐藏右侧栏", "4") { self.toolSidebar.fired() }
        item(view, "显示或隐藏本地目录", "1") { self.toolProject.fired() }
        item(view, "显示或隐藏文件传输", "2") { self.toolTransfer.fired() }
        item(view, "切换 AI 助手", "a", true) { self.topAI.fired() }
        item(view, "搜索目录", "p") { self.showFilter() }
        item(view, "刷新目录", "r") { for b in self.allBrowsers { b.refresh() } }
        let term = menu("终端")
        item(term, "显示或隐藏 SSH 终端", "3") { self.toggleTerminal() }
        item(term, "最大化或还原终端", "\r", true) { self.maximizeTerminal() }
        let shortcut = MenuCommand("切换远程终端", String(UnicodeScalar(96)!)) { self.toggleTerminal() }
        shortcut.keyEquivalentModifierMask = [.control]
        term.addItem(shortcut)
        item(term, "新建远程终端…", "t", true) {
            self.revealTerminal()
            self.terminalMenu()
        }
        item(term, "清屏", "k") {
            if self.terminalShown { self.bottom.terminal.clearScreen() }
        }
        item(term, "关闭当前终端", "") { if let s = self.bottom.terminal.selected { self.bottom.terminal.close(s) } }
        let win = menu("窗口")
        std(win, "最小化", "m", "performMiniaturize:")
        std(win, "缩放", "", "performZoom:")
        NSApp.windowsMenu = win
        let help = menu("帮助")
        item(help, "RepublicIDE 使用说明", "") { self.guide() }
        NSApp.mainMenu = bar
    }
}
final class Launcher: NSObject, NSApplicationDelegate {
    var desk: Desk?
    func applicationDidFinishLaunching(_ a: Notification) {
        if let path = Bundle.main.executableURL?.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Helpers/AskPass").path
        {
            setenv("KITEDESK_ASKPASS", path, 1)
        }
        let d = Desk()
        desk = d
        d.installMenu()
        d.launch()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let d = desk else { return .terminateNow }
        return d.busyActivity || d.stopAllowed() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { desk?.finish() }
}
#if !SFTP_TEST
    @main enum RepublicIDEApp {
        static func main() {
            let app = NSApplication.shared
            let launcher = Launcher()
            app.setActivationPolicy(.regular)
            DeskTheme.install(app)
            app.delegate = launcher
            withExtendedLifetime(launcher) { app.run() }
        }
    }
#endif
