import AppKit

@main
enum TerminalViewTest {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let rect = NSRect(x: 0, y: 0, width: 720, height: 194)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let terminal = TerminalView()
        var replies = Data()
        var sizes: [(Int, Int)] = []
        terminal.onInput = { replies.append($0) }
        terminal.onResize = { sizes.append(($0, $1)) }
        window.contentView = terminal
        terminal.focus()
        func feed(_ text: String) { terminal.feed(Data(text.utf8)) }
        func expect(_ text: String, line: Int = #line) {
            let output = terminal.plainText
            precondition(
                output == text, "L\(line): expected \(text.debugDescription); got \(output.debugDescription)")
        }
        let esc = "\u{1B}"
        let csi = esc + "["
        let em = ("M" as NSString).size(withAttributes: [.font: codeFace(13)]).width.rounded()
        func resize(_ cols: Int, _ rows: Int) {
            window.setContentSize(NSSize(width: 32 + em * CGFloat(cols), height: 14 + 18 * CGFloat(rows)))
            precondition(terminal.columns == cols && terminal.rows == rows)
            precondition(sizes.last?.0 == cols && sizes.last?.1 == rows)
        }
        func cursor(_ row: Int, _ col: Int, line: Int = #line) {
            feed(csi + "6n")
            let actual = String(decoding: replies, as: UTF8.self)
            precondition(actual == csi + "\(row);\(col)R", "L\(line): unexpected cursor \(actual.debugDescription)")
            replies.removeAll()
        }
        precondition(terminal.rows == 10 && terminal.columns > 75)
        precondition(sizes.last?.0 == terminal.columns)
        let unicode = "图标🪁cafe\u{301} 测试"
        for byte in unicode.utf8 { terminal.feed(Data([byte])) }
        expect(unicode)
        terminal.clear()
        feed("中文" + csi + "6n")
        precondition(replies == Data((csi + "1;5R").utf8))
        replies.removeAll()
        feed("\rZ")
        expect("Z 文")
        terminal.clear()
        for ch in (csi + "1;32m" + "green" + csi + "0m" + "\r\nline two").utf8 { terminal.feed(Data([ch])) }
        expect("green\nline two")
        feed("\r" + csi + "2Kprogress 10%\rcomplete" + csi + "K")
        expect("green\ncomplete")
        feed(csi + "1;3H" + csi + "2@!" + csi + "P")
        expect("gr!een\ncomplete")
        feed(csi + "1;2H" + esc + "7" + csi + "2;1HX" + esc + "8Y")
        expect("gY!een\nXomplete")
        feed(csi + "?1049h" + csi + "2J" + csi + "H" + "vim")
        expect("vim")
        feed(csi + "?1049l")
        expect("gY!een\nXomplete")
        feed(csi + "2J" + csi + "H")
        expect("")
        feed("a" + esc + "]52;c;dGVzdA==\u{7}b" + esc + "]8;;https://example.invalid" + esc + "\\c")
        feed(esc + "Pignore" + esc + "\\d" + esc + "]2;fake title\u{7}")
        expect("abcd")
        precondition(replies.isEmpty)
        terminal.clear()
        feed("ABC\u{8}D" + csi + "1D" + csi + "4hZ" + csi + "4l")
        expect("ABZD")
        terminal.clear()
        let long = String(repeating: "x", count: terminal.columns + 8)
        feed(long)
        expect(long)
        feed("\r\nnext")
        expect(long + "\nnext")
        terminal.clear()
        feed("a\r\nb\r\nc\r\nd" + csi + "2;3r" + csi + "3;1H\r\nnew")
        expect("a\nc\nnew\nd")
        terminal.resetTerminal()
        let history = (0..<2500).map { "entry-\($0)" }.joined(separator: "\r\n")
        terminal.feed(Data(history.utf8))
        let lines = terminal.plainText.components(separatedBy: "\n")
        precondition(lines.count <= 1600 + terminal.rows && lines.count > 1000)
        precondition(lines.last == "entry-2499")
        feed(csi + "?1049h")
        window.setContentSize(NSSize(width: 580, height: 115))
        precondition(terminal.rows == 5 && sizes.last?.1 == 5)
        feed("alt")
        expect("alt")
        feed(csi + "?1049l")
        precondition(terminal.plainText.hasSuffix("entry-2499"))
        resize(200, 6)
        precondition(terminal.plainText.components(separatedBy: "\n").count <= 160_000 / 200 + 6)
        precondition(terminal.plainText.hasSuffix("entry-2499"))
        terminal.resetTerminal()
        resize(8, 5)
        let mixed = "1234567汉字e\u{301}🙂!"
        feed(mixed)
        expect(mixed)  // A wide glyph must never leave a spurious space at the wrap.
        cursor(2, 8)
        resize(15, 4)
        cursor(1, 15)
        feed("?")
        cursor(2, 2)
        resize(8, 4)
        expect(mixed + "?")
        cursor(3, 2)
        resize(24, 4)
        cursor(1, 17)
        feed("   ")
        resize(9, 4)
        cursor(3, 2)
        feed("tail")
        expect(mixed + "?   tail")
        resize(24, 4)
        expect(mixed + "?   tail")

        terminal.resetTerminal()
        feed("12345678abcdef" + csi + "1;9H" + esc + "7" + csi + "1;12H")
        resize(8, 4)
        cursor(2, 4)
        feed(esc + "8")
        cursor(2, 1)
        feed("Z")
        resize(19, 4)
        cursor(1, 10)
        expect("12345678Zbcdef")
        feed(csi + "1;2H")
        resize(6, 1)
        cursor(1, 2)
        resize(19, 4)
        cursor(1, 2)
        expect("12345678Zbcdef")
        terminal.resetTerminal()
        resize(20, 7)
        feed("a\r\nb\r\nc\r\nd\r\ne\r\nf")
        resize(20, 2)
        cursor(2, 2)
        resize(20, 7)
        cursor(6, 2)
        expect("a\nb\nc\nd\ne\nf")
        feed(csi + "2;1H")
        resize(20, 1)
        cursor(1, 1)
        resize(20, 7)
        cursor(2, 1)
        expect("a\nb\nc\nd\ne\nf")
        terminal.resetTerminal()
        let scrollback = (0..<80).map { "记录 \($0)  " + mixed + "  --  结果" }
        feed(scrollback.joined(separator: "\r\n"))
        for (w, h) in [(7, 2), (48, 8), (9, 1), (13, 3), (80, 6)] {
            resize(w, h)
            expect(scrollback.joined(separator: "\n"))
        }
        feed(csi + "?1049h" + "screen-123456789")
        resize(8, 3)
        expect("screen-1")  // Full-screen applications own their grid.
        resize(47, 8)
        expect("screen-1")
        feed(csi + "?1049l" + "!")
        expect(scrollback.joined(separator: "\n") + "!")
        terminal.resetTerminal()
        feed(String(repeating: "0123456789", count: 3000) + "结束")
        resize(6, 1)
        precondition(terminal.plainText.utf8.count <= (1600 + 1) * 6 + 2)
        precondition(terminal.plainText.hasSuffix("0123456789结束"))
        resize(96, 6)
        feed("!")
        precondition(terminal.plainText.hasSuffix("0123456789结束!"))
        print("PASS normal-screen reflow, cursor and pending wrap, Chinese and emoji, alternate screen, history")
        terminal.resetTerminal()
        feed(csi + "99999999999;99999999999H" + csi + "999999999999@" + csi + "999999999999P")
        feed(csi + String(repeating: "1;", count: 500) + "m")
        terminal.resetTerminal()

        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code)!
            terminal.keyDown(with: event)
        }
        // Bypass the tester's current macOS input method for deterministic text.
        terminal.insertText("asd")
        key(8, "c", .control)
        key(2, "d", .control)
        key(6, "z", .control)
        key(36, "\r")
        key(48, "\t")
        key(53, esc)
        key(126, "\u{F700}")
        feed(csi + "?1h")
        key(123, "\u{F702}")
        terminal.setMarkedText(
            "han", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: 0, length: 0)
        )
        precondition(terminal.hasMarkedText())
        terminal.insertText("汉", replacementRange: NSRange(location: 0, length: 3))
        let expected = "asd\u{3}\u{4}\u{1A}\r\t" + esc + csi + "A" + esc + "OD汉"
        precondition(replies == Data(expected.utf8))
        precondition(!terminal.hasMarkedText())
        expect("")

        terminal.resetTerminal()
        window.setContentSize(rect.size)
        // Wide, narrow and CJK glyphs remain inside their exact terminal columns.
        // A colour change must not affect the next character's position.
        feed(csi + "?25l" + csi + "1;31mWW" + csi + "32mii" + csi + "34m汉" + csi + "31mW" + csi + "0m")
        resize(6, 1)
        window.setContentSize(rect.size)
        expect("WWii汉W")
        terminal.layoutSubtreeIfNeeded()
        let probe = terminal.bitmapImageRepForCachingDisplay(in: terminal.bounds)!
        terminal.cacheDisplay(in: terminal.bounds, to: probe)
        let scale = CGFloat(probe.pixelsWide) / terminal.bounds.width
        var painted = [Int](repeating: 0, count: 8)
        for column in painted.indices {
            let left = Int(CGFloat(16 + column * 8) * scale)
            let right = Int(CGFloat(16 + (column + 1) * 8) * scale)
            for x in left..<right {
                for y in 0..<probe.pixelsHigh {
                    guard let c = probe.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let rgb = [c.redComponent, c.greenComponent, c.blueComponent]
                    guard let peak = rgb.max(), peak > 0.45 else { continue }
                    let channel = [0, 0, 1, 1, 2, 2, 0, -1][column]
                    precondition(
                        rgb.firstIndex(of: peak) == channel, "A glyph escaped its cell at column \(column)")
                    painted[column] += 1
                }
            }
        }
        precondition(painted.prefix(7).allSatisfy { $0 > 0 } && painted[7] == 0)
        // Compare the same ANSI cells before, during, and after full-screen
        // mode. Include reverse video and a true-colour cyan background.
        terminal.resetTerminal()
        let colors =
            csi + "30;42m W " + csi + "30;46m W " + csi + "7;32;40m W "
            + csi + "0;30;48;2;0;255;255m W " + csi + "0m"
        func sampleHighlights(_ fullScreen: Bool) {
            terminal.layoutSubtreeIfNeeded()
            let bitmap = terminal.bitmapImageRepForCachingDisplay(in: terminal.bounds)!
            terminal.cacheDisplay(in: terminal.bounds, to: bitmap)
            for block in 0..<4 {
                let start = Int((16 + CGFloat(block * 3) * em) * scale)
                let cell = Int(em * scale)
                var fill = NSColor.black.usingColorSpace(.sRGB)!
                var text: CGFloat = 0
                for y in 0..<bitmap.pixelsHigh {
                    let bg = bitmap.colorAt(x: start + cell / 2, y: y)!.usingColorSpace(.sRGB)!
                    if bg.greenComponent > fill.greenComponent { fill = bg }
                    for x in (start + cell)..<(start + 2 * cell) {
                        let rgb = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                        text = max(text, min(rgb.redComponent, rgb.greenComponent, rgb.blueComponent))
                    }
                }
                if fullScreen {
                    precondition(fill.greenComponent > 0.21 && fill.greenComponent < 0.41 && text > 0.62)
                } else {
                    precondition(fill.greenComponent > 0.65)
                }
                if block.isMultiple(of: 2) {
                    precondition(
                        fill.greenComponent > fill.blueComponent && fill.greenComponent > fill.redComponent)
                } else {
                    precondition(fill.greenComponent > fill.redComponent && fill.blueComponent > fill.redComponent)
                }
            }
        }
        feed(csi + "?25l" + colors)
        sampleHighlights(false)
        feed(csi + "?1049h" + colors)
        sampleHighlights(true)
        feed(csi + "?1049l")
        sampleHighlights(false)
        print("PASS alternate-screen muted ANSI backgrounds, readable text and normal-screen colours")
        terminal.resetTerminal()
        feed(csi + "1;32muser@cluster" + csi + "0m:" + csi + "34m~/project" + csi + "0m$ ls -lh\r\n")
        feed(
            csi + "38;5;213mresults" + csi + "0m    " + csi + "38;2;106;192;255mscripts" + csi
                + "0m    record.tsv\r\n")
        feed("数据导出  " + csi + "1;33m进行中" + csi + "0m   98%\r\n")
        feed("user@cluster:~/project$ ")
        terminal.layoutSubtreeIfNeeded()
        let snapshot = terminal.bitmapImageRepForCachingDisplay(in: terminal.bounds)!
        terminal.cacheDisplay(in: terminal.bounds, to: snapshot)
        if CommandLine.arguments.contains("--preview") {
            let url = URL(fileURLWithPath: ".build/terminal-view.png")
            try snapshot.representation(using: .png, properties: [:])!.write(to: url)
        }
        if CommandLine.arguments.count == 2 && CommandLine.arguments[1].hasSuffix(".png") {
            terminal.resetTerminal()
            resize(126, 14)
            feed(csi + "?1049h" + csi + "?25l" + csi + "H")
            let lines = [
                "  " + csi + "36mCPU" + csi + "0m[" + csi + "32m|||||||||" + csi + "31m||" + csi
                    + "0m                         28.5%]      " + csi + "36mTasks: " + csi
                    + "0m48, 102 thr, 2 running                  离线配色示例",
                "  " + csi + "36mMem" + csi + "0m[" + csi + "32m||||||||||||" + csi + "33m||||||" + csi
                    + "0m             12.4G/64G]      " + csi + "36mLoad average: " + csi + "0m1.23  1.14  1.06",
                "  " + csi + "36mSwp" + csi + "0m[                                  0K/8.0G]      " + csi
                    + "36mUptime: " + csi + "0m3 days, 08:12:55",
                "", "  Main    I/O",
                "    PID USER       PRI  NI   VIRT    RES   SHR S   CPU%  MEM%    TIME+  Command",
                "  18234 demo        20   0  2586M   514M  8112 R   62.0   0.8  4:07.21  python3 summary.py",
                "  18022 demo        20   0  1024M   176M  3904 S   13.2   0.3  0:38.42  node app.js",
                "  19084 demo        20   0  12048   5960  3328 R    1.3   0.0  0:02.18  htop",
                "  17904 demo        20   0  14564   6772  4032 S    0.0   0.0  0:00.05  -bash",
                "  17896 demo        20   0  16560   5880  3896 S    0.0   0.0  0:00.02  sshd: demo@pts/1",
                "", "",
                " F1 Help    F2 Setup    F3 Search    F4 Filter    F5 Tree    F6 SortBy    F7 Nice-    F8 Nice+    F9 Kill    F10 Quit",
            ]
            for (n, line) in lines.enumerated() {
                let color = (n == 5 ? "30;42m" : n == 7 || n == 13 ? "30;46m" : "0m")
                feed(csi + String(n + 1) + ";1H" + csi + color + line)
                if color != "0m" { feed(String(repeating: " ", count: 126 - line.count)) }
                feed(csi + "0m")
            }
            terminal.layoutSubtreeIfNeeded()
            let bitmap = terminal.bitmapImageRepForCachingDisplay(in: terminal.bounds)!
            terminal.cacheDisplay(in: terminal.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print(
            "TerminalView PASS · UTF-8, cursor, erase, CSI, alt-screen, scrollback, resize, keyboard, IME, rendering"
        )
    }
}
