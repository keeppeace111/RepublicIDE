import AppKit

private final class TestPreferences: UserDefaults {
    private var entries = [String: String]()
    override func string(forKey key: String) -> String? { entries[key] }
    override func set(_ value: Any?, forKey key: String) { entries[key] = value as? String }
}

@main enum ThemeTest {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let preferences = TestPreferences()
        DeskTheme.install(app, defaults: preferences)
        precondition(DeskTheme.current == .system && app.appearance == nil)
        DeskTheme.dark.apply(to: app, saveTo: preferences)
        DeskTheme.light.apply(to: app, saveTo: nil)
        DeskTheme.install(app, defaults: preferences)
        precondition(DeskTheme.current == .dark && DeskTheme.dark(app.effectiveAppearance))

        let temp = kdFM.temporaryDirectory.appendingPathComponent("RepublicIDE-Theme-" + UUID().uuidString)
        try kdFM.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? kdFM.removeItem(at: temp) }
        let desk = Desk(testing: true)
        desk.loadExample(temp.path, reveal: true)
        let deadline = Date().addingTimeInterval(6)
        while (desk.tabs.current == nil || desk.project.count < 10) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        }
        guard let buffer = desk.tabs.current else { throw KError("Example did not load") }
        if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") { desk.brand.image = icon }
        let note = "# 各服务平均响应时间\n"
        buffer.editor.insertSnippet(note)
        precondition(buffer.dirty)
        let selection = NSRange(location: note.utf16.count + 5, length: 7)
        buffer.editor.selectedRange = selection
        let text = buffer.editor.text

        // Synthetic cells only. No PTY is started and no host is contacted.
        let panel = desk.bottom.terminal
        let profile = SSHProfile(name: "示例节点", host: "sample.invalid", user: "demo", port: 22, identity: "", folder: "~")
        let session = ShellSession(profile, path: nil, id: 1)
        session.hasOutput = true
        panel.sessions.append(session)
        panel.header.add(session.tab, session.close)
        panel.add(session.screen)
        panel.switchTo(session)
        let prompt = "\u{1b}[32mdemo\u{1b}[0m  \u{1b}[34mExampleProject\u{1b}[0m  $ "
        session.screen.feed(Data((prompt + "python3 scripts/summary.py\r\nWeb  4.55\r\nAPI  5.85\r\n" + prompt).utf8))

        func verify(_ dark: Bool) {
            desk.arrange()
            desk.root.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.14))
            desk.root.layoutSubtreeIfNeeded()
            let views: [NSView] = [desk.root, desk.top, desk.ai, desk.nav, panel.header, buffer.editor]
            for view in views {
                precondition(DeskTheme.dark(view.effectiveAppearance) == dark, "Wrong appearance for \(view)")
                guard let cg = view.layer?.backgroundColor, let actual = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else {
                    preconditionFailure("Missing background for \(view)")
                }
                precondition(dark ? actual.greenComponent < 0.25 : actual.greenComponent > 0.75,
                             "Stale background for \(view): \(actual)")
            }
            precondition(desk.tabs.current === buffer && buffer.dirty && buffer.editor.text == text)
            precondition(buffer.editor.selectedRange == selection)
            precondition(panel.selected === session && session.screen.plainText.contains("Web  4.55"))
        }

        func select(_ mode: DeskTheme) {
            let menu = desk.appearanceMenu()
            precondition(menu.items.map(\.title) == ["黑色", "浅色", "跟随系统"])
            (menu.item(withTitle: mode.title) as! MenuCommand).fire()
            precondition(desk.appearanceMenu().items.filter { $0.state == .on }.map(\.title) == [mode.title])
        }

        func snapshot(_ index: Int) throws {
            guard CommandLine.arguments.count > index else { return }
            let view = desk.root
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw KError("Snapshot failed") }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = URL(fileURLWithPath: CommandLine.arguments[index])
            try rep.representation(using: .png, properties: [:])!.write(to: url)
        }
        verify(true)
        try snapshot(2)
        select(.light)
        verify(false)
        try snapshot(1)
        select(.dark)
        verify(true)
        select(.system)
        precondition(app.appearance == nil)
        verify(DeskTheme.dark(app.effectiveAppearance))
        // Exercise AppKit's effective-appearance observation without changing macOS.
        app.appearance = NSAppearance(named: .aqua)
        verify(false)
        app.appearance = NSAppearance(named: .darkAqua)
        verify(true)
        app.appearance = nil
        let originalStyle = DeskType.current
        let custom = DeskType(ui:15,code:18,terminal:17,dark:0xE9D391,light:0x18385C)
        desk.applyTypography(custom)
        desk.root.layoutSubtreeIfNeeded()
        precondition(DeskType.current == custom && DeskType.terminalFont(false).pointSize == 17)
        precondition(!desk.tabs.editAlert.isHidden && !desk.tabs.saveButton.isHidden)
        desk.toolTerminal.fired()
        precondition(!desk.terminalShown && panel.isHidden)
        desk.toolTerminal.fired()
        precondition(desk.terminalShown && !panel.isHidden && panel.selected === session)
        precondition(buffer.editor.text == text && buffer.editor.selectedRange == selection)
        desk.applyTypography(originalStyle)
        print("PASS typography, unsaved alert, terminal button and session preservation")
        print("PASS theme preference and menus, live change, editor and terminal retained")
    }
}
