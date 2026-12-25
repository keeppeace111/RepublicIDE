import AppKit
import CoreText

// The terminal keeps character cells, not append-only formatted output. A PTY
// can revisit any cell during command editing, progress updates and full-screen UI.
private struct VTStyle: Equatable {
    var fg: Int32 = -1
    var bg: Int32 = -1
    var bold = false, faint = false, italic = false, underline = false
    var inverse = false, hidden = false, strike = false

    static let ansi: [Int32] = [
        0x31343A, 0xED737A, 0x7FC48A, 0xE2B975, 0x75A6FC, 0xBB91E7, 0x63C6CC, 0xCED1D8,
        0x85898F, 0xFF9296, 0x9BE4A2, 0xF9D38A, 0x9CC4FF, 0xD8AEFC, 0x8BE1EC, 0xF7F8FA,
    ]

    static func palette(_ index: Int) -> Int32 {
        let n = min(255, max(0, index))
        if n < 16 { return ansi[n] }
        if n >= 232 { return Int32((8 + (n - 232) * 10) * 0x010101) }
        let m = n - 16
        func step(_ v: Int) -> Int { v == 0 ? 0 : 55 + v * 40 }
        return Int32(step(m / 36) << 16 | step(m / 6 % 6) << 8 | step(m % 6))
    }

    mutating func sgr(_ codes: [Int]) {
        var i = 0
        while i < codes.count {
            let a = codes[i]
            i += 1
            switch a {
            case 0: self = VTStyle()
            case 1: bold = true
            case 2: faint = true
            case 3: italic = true
            case 4, 21: underline = true
            case 7: inverse = true
            case 8: hidden = true
            case 9: strike = true
            case 22:
                bold = false
                faint = false
            case 23: italic = false
            case 24: underline = false
            case 27: inverse = false
            case 28: hidden = false
            case 29: strike = false
            case 30...37: fg = Self.palette(a - 30)
            case 40...47: bg = Self.palette(a - 40)
            case 90...97: fg = Self.palette(a - 90 + 8)
            case 100...107: bg = Self.palette(a - 100 + 8)
            case 39: fg = -1
            case 49: bg = -1
            case 38, 48:
                let rgb: Int32
                if i + 1 < codes.count, codes[i] == 5 {
                    rgb = Self.palette(codes[i + 1])
                    i += 2
                } else if i + 3 < codes.count, codes[i] == 2 {
                    let red = min(255, max(0, codes[i + 1]))
                    let green = min(255, max(0, codes[i + 2]))
                    let blue = min(255, max(0, codes[i + 3]))
                    rgb = Int32(red << 16 | green << 8 | blue)
                    i += 4
                } else {
                    return
                }
                if a == 38 { fg = rgb } else { bg = rgb }
            default: break
            }
        }
    }
}

private struct VTCell {
    var text = " "
    var style = VTStyle()
    var width: UInt8 = 1  // 0 is the second column of a wide glyph.
    var printed = false    // Deliberate spaces must survive reflow.
}

private struct VTLine {
    var cells: [VTCell]
    // A two-column character can wrap one column early. That last unused
    // column is padding, not a space in the original text.
    var wrapAt: Int?
    var wrapped: Bool { wrapAt != nil }
    var used: Int {
        if let wrapAt { return min(wrapAt, cells.count) }
        var end = cells.count
        while end > 0 {
            let c = cells[end - 1]
            if c.printed || c.style.bg != -1 || c.text != " " { break }
            end -= 1
        }
        return end
    }

    init(_ width: Int, _ blank: VTCell = VTCell()) {
        cells = Array(repeating: blank, count: width)
    }

    func string(from: Int, to: Int, trim: Bool) -> String {
        var first = min(cells.count, max(0, from))
        if first < cells.count, first > 0, cells[first].width == 0 { first -= 1 }
        var end = min(to, cells.count, wrapAt ?? cells.count)
        if trim {
            while end > first && cells[end - 1].text == " " { end -= 1 }
        }
        guard first < end else { return "" }
        var text = ""
        for i in first..<end { text.append(cells[i].text) }
        return text
    }

    mutating func fixSplit(at x: Int, blank: VTCell) {
        if x > 0 && x < cells.count && cells[x].width == 0 {
            cells[x - 1] = blank
            cells[x] = blank
        }
    }

    mutating func erase(_ start: Int, _ end: Int, _ blank: VTCell) {
        let a = max(0, start)
        let b = min(end, cells.count)
        guard a < b else { return }
        fixSplit(at: a, blank: blank)
        fixSplit(at: b, blank: blank)
        for i in a..<b { cells[i] = blank }
        if b == cells.count { wrapAt = nil }
    }

    mutating func shift(_ x: Int, count: Int, right: Bool, blank: VTCell) {
        let end = cells.count
        let n = min(max(count, 0), end - x)
        guard n > 0 else { return }
        fixSplit(at: x, blank: blank)
        if right {
            fixSplit(at: end - n, blank: blank)
            cells.removeLast(n)
            cells.insert(contentsOf: repeatElement(blank, count: n), at: x)
        } else {
            fixSplit(at: x + n, blank: blank)
            cells.removeSubrange(x..<(x + n))
            cells.append(contentsOf: repeatElement(blank, count: n))
        }
        wrapAt = nil
    }
}

private final class VTScreen {
    var grid: [VTLine]
    var x = 0, y = 0, top = 0, bottom: Int
    var style = VTStyle()
    var saved = (0, 0, VTStyle(), false)
    var pendingWrap = false, origin = false, insert = false
    var blank: VTCell { VTCell(style: VTStyle(bg: style.bg)) }

    init(_ cols: Int, _ rows: Int) {
        grid = Array(repeating: VTLine(cols), count: rows)
        bottom = rows - 1
    }

    // Alternate-screen programs address the grid directly and redraw on SIGWINCH.
    func resizeGrid(_ cols: Int, _ rows: Int) {
        if grid.count > rows {
            let count = max(0, y - rows + 1)
            grid = Array(grid[count..<(count + rows)])
            y -= count
            saved.1 = max(0, saved.1 - count)
        } else if rows > grid.count {
            grid.append(contentsOf: repeatElement(VTLine(cols), count: rows - grid.count))
        }
        for i in grid.indices {
            let n = grid[i].cells.count
            if n > cols {
                grid[i].fixSplit(at: cols, blank: VTCell())
                grid[i].cells.removeLast(n - cols)
            } else if n < cols {
                grid[i].cells.append(contentsOf: repeatElement(VTCell(), count: cols - n))
            }
        }
        x = min(cols - 1, x)
        top = 0
        bottom = rows - 1
        pendingWrap = false
        saved.3 = false
    }

    static let historyRows = 1600, historyCells = 160_000
    // A short viewport can clip text *below* a cursor moved up for editing.
    // Preserve it through a resize gesture, until the shell writes a new grid.
    var clipped: [VTLine] = []

    func resizeNormal(_ cols: Int, _ rows: Int, history: inout [VTLine], scroll: inout Int) {
        top = 0
        bottom = rows - 1
        if !clipped.isEmpty {
            grid.append(contentsOf: clipped)
            clipped.removeAll()
        }
        let limit = min(Self.historyRows, Self.historyCells / cols)
        let last = max(y, grid.lastIndex(where: { $0.used > 0 }) ?? 0)
        if grid[0].cells.count == cols {
            // No horizontal change. Restore rows pushed into scrollback as
            // the terminal grows, without scanning or copying the history.
            let shift = rows > grid.count
                ? -min(history.count, rows - grid.count) : min(y, max(0, last + 1 - rows))
            if shift > 0 {
                history.append(contentsOf: grid.prefix(shift))
                history.removeFirst(max(0, history.count - limit))
                grid.removeFirst(shift)
            } else if shift < 0 {
                grid.insert(contentsOf: history.suffix(-shift), at: 0)
                history.removeLast(-shift)
            }
            if scroll > 0 { scroll = min(history.count, max(0, scroll + shift)) }
            if grid.count > rows {
                clipped = Array(grid.prefix(last + 1 - shift).dropFirst(rows).prefix(limit - history.count))
                grid.removeLast(grid.count - rows)
            }
            grid.append(contentsOf: repeatElement(VTLine(cols), count: rows - grid.count))
            y -= shift
            saved.1 = min(rows - 1, max(0, saved.1 - shift))
            return
        }

        // Treat soft-wrapped fragments as a single stream even where the
        // viewport meets scrollback. Copy whole runs, including their styles.
        let source = history + grid.prefix(last + 1)
        let cursorRow = history.count + y, savedRow = history.count + saved.1
        let cursorX = x + (pendingWrap ? 1 : 0), savedX = saved.0 + (saved.3 ? 1 : 0)
        let anchorRow = history.count - scroll
        var cursor = (0, 0), bookmark = (0, 0), anchor = 0, stopAfter = Int.max
        var output: [VTLine] = []
        var line = VTLine(cols), column = 0, dropped = 0
        func emit(_ wrap: Bool) {
            if wrap { line.wrapAt = column }
            output.append(line)
            line = VTLine(cols)
            column = 0
            // A very long line can turn into thousands of rows on a drag.
            // Evict in batches rather than building an unbounded scratch grid.
            if output.count >= limit + rows + 64 {
                output.removeFirst(64)
                dropped += 64
            }
        }
        packing: for (index, old) in source.enumerated() {
            let end = max(old.used, index == cursorRow ? cursorX : 0, index == savedRow ? savedX : 0)
            var start = 0
            repeat {
                if dropped + output.count >= stopAfter { break packing }
                var stop = min(end, start + cols - column)
                if stop < end && old.cells[stop].width == 0 { stop -= 1 }
                if stop == start && start < end {
                    emit(true)
                    continue
                }
                let row = dropped + output.count
                if index == anchorRow && start == 0 { anchor = row }
                if index == cursorRow && cursorX >= start && (cursorX < stop || stop == end) {
                    cursor = (column + cursorX - start, row)
                    stopAfter = row + rows + limit
                }
                if index == savedRow && savedX >= start && (savedX < stop || stop == end) {
                    bookmark = (column + savedX - start, row)
                }
                let next = column + stop - start
                line.cells.replaceSubrange(column..<next, with: old.cells[start..<stop])
                column = next
                start = stop
                if start < end { emit(true) }
            } while start < end
            if !old.wrapped || index == source.count - 1 { emit(false) }
        }
        let first = max(0, min(output.count - rows, cursor.1 - dropped))
        history = Array(output.prefix(first).suffix(limit))
        if scroll > 0 { scroll = max(0, min(history.count, first + dropped - anchor)) }
        clipped = Array(output.dropFirst(first + rows).prefix(limit - history.count))
        grid = Array(output.dropFirst(first).prefix(rows))
        grid.append(contentsOf: repeatElement(VTLine(cols), count: rows - grid.count))
        x = min(cols - 1, cursor.0)
        y = max(0, cursor.1 - dropped - first)
        pendingWrap = cursor.0 == cols
        saved.0 = min(cols - 1, bookmark.0)
        saved.1 = min(rows - 1, max(0, bookmark.1 - dropped - first))
        saved.3 = bookmark.0 == cols
    }
}

private enum VTParserState { case ground, esc, csi, string, stringEscape, charset, ignoreOne }

final class TerminalView: NSView, NSTextInputClient {
    var onInput: ((Data) -> Void)?
    var onResize: ((Int, Int) -> Void)?
    private(set) var columns = 80
    private(set) var rows = 24
    private var page = VTScreen(80, 24)
    private var mainPage: VTScreen?
    private var history = [VTLine]()
    private var historyCells = 0
    private var scrollOffset = 0
    private var wheelRemainder: CGFloat = 0
    private var selected: Range<Int>?
    private var anchor = 0
    private var marked = ""
    private var markedSelection = NSRange(location: 0, length: 0)
    private var parser: VTParserState = .ground
    private var utf8Tail = [UInt8]()
    private var params = ""
    private var decGraphics = false
    private var autoWrap = true, newLine = false, appKeys = false
    private var visibleCursor = true, bracketedPaste = false
    private var cursorStyle = 0
    private var historyCount: Int { mainPage == nil ? history.count : 0 }
    private let left: CGFloat = 16, top: CGFloat = 7
    private var rowHeight: CGFloat = CGFloat(DeskType.current.terminal + 5)
    private var regular = DeskType.terminalFont(false)
    private var bold = DeskType.terminalFont(true)
    private var cellWidth = max(1, ("M" as NSString).size(withAttributes: [.font: DeskType.terminalFont(false)]).width.rounded())
    func refreshTypography() {
        regular = DeskType.terminalFont(false)
        bold = DeskType.terminalFont(true)
        rowHeight = CGFloat(DeskType.current.terminal + 5)
        cellWidth = max(1, ("M" as NSString).size(withAttributes: [.font: regular]).width.rounded())
        asciiGlyphs.removeAll()
        fitGrid()
        needsDisplay = true
    }
    private struct Glyph {
        let line: CTLine
        let ink: CGRect
        let advance: CGFloat
    }
    private var asciiGlyphs = [Int: Glyph]()
    private let darkBackground: Int32 = 0x16171A
    private static let lightANSI: [Int32] = [
        0x21242B, 0xAE3C41, 0x146E3F, 0x90571B, 0x255AB4, 0x824FA4, 0x006C73, 0x414B5A,
        0x626C7B, 0xB3384D, 0x1B733B, 0x884F0C, 0x1B5CAA, 0x8543A3, 0x056875, 0x263143,
    ]

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    convenience init() { self.init(frame: .zero) }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        setAccessibilityLabel("终端")
        fitGrid()
    }
    required init?(coder: NSCoder) { fatalError("Programmatic terminal view") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitGrid()
    }

    // Called after AppKit layout as well as explicit frame sizing. Some frame
    // changes (e.g. a collapsed or formerly hidden pane) skip setFrameSize.
    func fitGrid() {
        guard bounds.width >= 80, bounds.height >= 24 else { return }
        let w = max(2, min(640, Int((bounds.width - left * 2) / cellWidth)))
        let h = max(1, min(260, Int((bounds.height - top * 2) / rowHeight)))
        guard w != columns || h != rows else { return }
        columns = w
        rows = h
        (mainPage ?? page).resizeNormal(w, h, history: &history, scroll: &scrollOffset)
        historyCells = history.count * w
        if mainPage != nil { page.resizeGrid(w, h) }
        selected = nil
        needsDisplay = true
        onResize?(w, h)
    }

    func focus() { window?.makeFirstResponder(self) }
    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    private func row(_ index: Int) -> VTLine {
        if index < historyCount { return history[index] }
        return page.grid[min(rows - 1, max(0, index - historyCount))]
    }

    private func contents(_ range: Range<Int>?) -> String {
        let stride = columns + 1
        let end = historyCount + rows - 1
        let first = max(0, (range?.lowerBound ?? 0) / stride)
        let last = min(end, max(0, (range.map { $0.upperBound - 1 } ?? (end * stride + columns)) / stride))
        guard first <= last else { return "" }
        var result = ""
        for idx in first...last {
            let line = row(idx)
            let a = max(0, (range?.lowerBound ?? 0) - idx * stride)
            let b = range.map { min(columns, $0.upperBound - idx * stride) } ?? line.cells.count
            result += line.string(from: a, to: b, trim: !line.wrapped)
            if idx < last && !line.wrapped { result += "\n" }
        }
        while result.last == "\n" { result.removeLast() }
        return result
    }
    var plainText: String { contents(nil) }

    func clear() {
        history.removeAll(keepingCapacity: false)
        historyCells = 0
        scrollOffset = 0
        selected = nil
        page = VTScreen(columns, rows)
        needsDisplay = true
    }

    func resetTerminal() {
        mainPage = nil
        clear()
        parser = .ground
        utf8Tail.removeAll()
        params = ""
        decGraphics = false
        newLine = false
        autoWrap = true
        appKeys = false
        visibleCursor = true
        bracketedPaste = false
        cursorStyle = 0
        unmarkText()
    }

    private func remember(_ line: VTLine) {
        history.append(line)
        historyCells += line.cells.count
        if scrollOffset > 0 { scrollOffset += 1 }
        if history.count > VTScreen.historyRows || historyCells > VTScreen.historyCells {
            var count = 0
            while count < history.count && (history.count - count > 1500 || historyCells > 150_000) {
                historyCells -= history[count].cells.count
                count += 1
            }
            history.removeFirst(count)
            selected = nil
        }
        scrollOffset = min(scrollOffset, history.count)
    }

    private func scroll(up: Bool, at first: Int, n: Int = 1, record: Bool = true) {
        let last = page.bottom
        guard first >= 0, first <= last else { return }
        page.clipped.removeAll()
        let count = min(max(n, 1), last - first + 1)
        let blank = VTLine(columns, page.blank)
        if up {
            if record && first == 0 && last == rows - 1 && mainPage == nil {
                for i in 0..<count { remember(page.grid[i]) }
            }
            page.grid.removeSubrange(first..<(first + count))
            page.grid.insert(contentsOf: repeatElement(blank, count: count), at: last + 1 - count)
        } else {
            page.grid.removeSubrange((last + 1 - count)...last)
            page.grid.insert(contentsOf: repeatElement(blank, count: count), at: first)
        }
    }

    private func advance() {
        page.pendingWrap = false
        if page.y == page.bottom { scroll(up: true, at: page.top) } else { page.y = min(rows - 1, page.y + 1) }
    }

    private func move(_ x: Int, _ y: Int) {
        page.x = min(columns - 1, max(0, x))
        page.y = min(page.origin ? page.bottom : rows - 1, max(page.origin ? page.top : 0, y))
        page.pendingWrap = false
    }

    private func save() { page.saved = (page.x, page.y, page.style, page.pendingWrap) }
    private func restore() {
        page.style = page.saved.2
        move(page.saved.0, page.saved.1)
        page.pendingWrap = page.saved.3 && autoWrap
    }

    private func glyphWidth(_ s: Unicode.Scalar) -> Int {
        if s.value < 0x300 { return 1 }
        switch s.value {
        case 0x200B...0x200F, 0xFE00...0xFE0F, 0x1F3FB...0x1F3FF: return 0
        case 0x1100...0x115F, 0x2329...0x232A, 0x2E80...0xA4CF, 0xAC00...0xD7A3,
            0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF01...0xFF60,
            0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
            return 2
        default:
            if s.properties.generalCategory == .nonspacingMark || s.properties.generalCategory == .enclosingMark {
                return 0
            }
            return s.properties.isEmojiPresentation ? 2 : 1
        }
    }

    private func write(_ scalar: Unicode.Scalar) {
        if !page.clipped.isEmpty { page.clipped.removeAll() }
        let w = glyphWidth(scalar)
        if w == 0 || scalar.value >= 0x2000 {
            var x = page.x - (page.pendingWrap ? 0 : 1)
            if x > 0 && page.grid[page.y].cells[x].width == 0 { x -= 1 }
            if x >= 0 {
                let previous = page.grid[page.y].cells[x].text
                if w == 0 || previous.unicodeScalars.last?.value == 0x200D {
                    if previous.utf8.count < 80 { page.grid[page.y].cells[x].text.unicodeScalars.append(scalar) }
                    return
                }
            }
            if w == 0 { return }
        }
        if page.pendingWrap || page.x + w > columns {
            if autoWrap {
                let gap = !page.pendingWrap && page.grid[page.y].cells[page.x].text == " "
                page.grid[page.y].wrapAt = gap ? page.x : columns
                page.x = 0
                advance()
            } else if page.x + w > columns {
                return
            }
        }
        let x = page.x
        let y = page.y
        let blank = page.blank
        if page.insert { page.grid[y].shift(x, count: w, right: true, blank: blank) }
        page.grid[y].fixSplit(at: x, blank: blank)
        page.grid[y].fixSplit(at: x + w, blank: blank)
        if let end = page.grid[y].wrapAt, x + w > end { page.grid[y].wrapAt = x + w }
        let value: String
        if decGraphics && scalar.value >= 0x60 && scalar.value <= 0x7E {
            value = Self.dec[Int(scalar.value) - 0x60]
        } else {
            value = String(scalar)
        }
        page.grid[y].cells[x] = VTCell(text: value, style: page.style, width: UInt8(w), printed: true)
        if w == 2 { page.grid[y].cells[x + 1] = VTCell(text: "", style: page.style, width: 0) }
        page.pendingWrap = x + w >= columns && autoWrap
        page.x = min(columns - 1, x + w)
    }
    private static let dec = "◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·".map { String($0) }

    // Leave an incomplete trailing UTF-8 scalar for the next PTY read.
    func feed(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        var input = utf8Tail
        input.append(contentsOf: bytes)
        utf8Tail.removeAll(keepingCapacity: true)
        var start = input.count - 1
        while start > 0 && (input[start] & 0xC0) == 0x80 && input.count - start < 4 { start -= 1 }
        let lead = input[start]
        let expected =
            lead >= 0xF0 && lead <= 0xF4 ? 4 : lead >= 0xE0 && lead < 0xF0 ? 3 : lead >= 0xC2 && lead < 0xE0 ? 2 : 1
        if expected > input.count - start {
            utf8Tail.append(contentsOf: input[start...])
            input.removeLast(utf8Tail.count)
        }
        let text = String(decoding: input, as: UTF8.self)
        for scalar in text.unicodeScalars { parse(scalar) }
        needsDisplay = true
    }

    private func parse(_ ch: Unicode.Scalar) {
        let n = ch.value
        if n == 0x18 || n == 0x1A {
            parser = .ground
            return
        }
        // OSC / DCS / APC / PM / SOS never enter the local UI, clipboard or shell.
        if parser == .string || parser == .stringEscape {
            if n == 7 || n == 0x9C || (parser == .stringEscape && n == 0x5C) {
                parser = .ground
            } else {
                parser = n == 27 ? .stringEscape : .string
            }
            return
        }
        if n == 27 {
            parser = .esc
            return
        }
        if n < 32 || (n >= 127 && n < 160) {
            switch n {
            case 8: move(page.x - 1, page.y)
            case 9: move((page.x / 8 + 1) * 8, page.y)
            case 10...12:
                if newLine { page.x = 0 }
                advance()
            case 13: move(0, page.y)
            case 0x9B:
                params = ""
                parser = .csi
            case 0x90, 0x98, 0x9D, 0x9E, 0x9F: parser = .string
            default: break
            }
            return
        }
        switch parser {
        case .ground: write(ch)
        case .esc:
            parser = .ground
            switch ch {
            case "[":
                params = ""
                parser = .csi
            case "]", "P", "X", "^", "_": parser = .string
            case "(": parser = .charset
            case ")", "*", "+", "%", "#": parser = .ignoreOne
            case "7": save()
            case "8": restore()
            case "D": advance()
            case "E":
                page.x = 0
                advance()
            case "M":
                page.pendingWrap = false
                if page.y == page.top { scroll(up: false, at: page.top) } else { move(page.x, page.y - 1) }
            case "c": resetTerminal()
            default: break
            }
        case .charset:
            decGraphics = ch == "0"
            parser = .ground
        case .ignoreOne: parser = .ground
        case .csi:
            if n >= 0x40 && n <= 0x7E {
                parser = .ground
                if params.count <= 150 { csi(ch, params) }
            } else if n >= 0x20 && n <= 0x3F && params.count <= 150 {
                params.unicodeScalars.append(ch)
            }
        default: break
        }
    }

    private func csi(_ end: Unicode.Scalar, _ body: String) {
        // xterm's keyboard-extension and secondary-device controls are not SGR.
        guard body.first != ">" && body.first != "!" else { return }
        let isPrivate = body.first == "?"
        let raw = body.drop(while: { $0 == "?" }).trimmingCharacters(in: .whitespaces)
        var codes = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ";" || $0 == ":" })
            .map { min(100_000, max(0, Int($0) ?? 0)) }
        if codes.isEmpty { codes = [0] }
        let a = codes[0]
        let n = max(1, a)
        let second = codes.count > 1 ? codes[1] : 0
        let x = page.x
        let y = page.y
        let origin = page.origin ? page.top : 0
        let blank = page.blank
        if !page.clipped.isEmpty && "KJX@P".unicodeScalars.contains(end) { page.clipped.removeAll() }
        switch end {
        case "A":
            move(x, max(y >= page.top ? page.top : 0, y - n))
        case "B", "e":
            move(x, min(y <= page.bottom ? page.bottom : rows - 1, y + n))
        case "C", "a": move(x + n, y)
        case "D": move(x - n, y)
        case "E": move(0, y + n)
        case "F": move(0, y - n)
        case "G", "\u{60}": move(n - 1, y)
        case "d": move(x, n - 1 + origin)
        case "H", "f": move(max(1, second) - 1, n - 1 + origin)
        case "I": move((x / 8 + n) * 8, y)
        case "Z": move(max(0, (x - 1) / 8 - n + 1) * 8, y)
        case "s": save()
        case "u": restore()
        case "m": page.style.sgr(codes)
        case "r":
            let b = second == 0 ? rows : min(rows, second)
            if n < b {
                page.top = n - 1
                page.bottom = b - 1
                move(0, page.origin ? page.top : 0)
            }
        case "K":
            page.grid[y].erase(a == 0 ? x : 0, a == 1 ? x + 1 : columns, blank)
            page.pendingWrap = false
        case "J":
            switch a {
            case 0:
                page.grid[y].erase(x, columns, blank)
                for i in (y + 1)..<rows { page.grid[i] = VTLine(columns, blank) }
            case 1:
                for i in 0..<y { page.grid[i] = VTLine(columns, blank) }
                page.grid[y].erase(0, x + 1, blank)
            case 2: page.grid = Array(repeating: VTLine(columns, blank), count: rows)
            case 3:
                history.removeAll()
                historyCells = 0
                scrollOffset = 0
                selected = nil
            default: break
            }
            page.pendingWrap = false
        case "X": page.grid[y].erase(x, x + n, blank)
        case "@", "P":
            page.pendingWrap = false
            page.grid[y].shift(x, count: n, right: end == "@", blank: blank)
        case "M", "L":
            if y >= page.top && y <= page.bottom { scroll(up: end == "M", at: y, n: n, record: false) }
        case "S", "T": scroll(up: end == "S", at: page.top, n: n)
        case "q": if body.contains(" ") { cursorStyle = a }
        case "h", "l":
            let set = end == "h"
            for code in codes {
                if isPrivate {
                    switch code {
                    case 1: appKeys = set
                    case 6:
                        page.origin = set
                        move(0, set ? page.top : 0)
                    case 7:
                        autoWrap = set
                        page.pendingWrap = false
                    case 25: visibleCursor = set
                    case 1048: if set { save() } else { restore() }
                    case 47, 1047, 1049:
                        if set && mainPage == nil {
                            mainPage = page
                            page = VTScreen(columns, rows)
                        } else if !set, let normal = mainPage {
                            page = normal
                            mainPage = nil
                        }
                        selected = nil
                        scrollOffset = 0
                    case 2004: bracketedPaste = set
                    default: break
                    }
                } else if code == 4 {
                    page.insert = set
                } else if code == 20 {
                    newLine = set
                }
            }
        case "t":
            if a == 18 && !isPrivate { reply("\u{1B}[8;\(rows);\(columns)t") }
        case "n":
            if a == 5 { reply("\u{1B}[0n") }
            if a == 6 { reply("\u{1B}[" + (isPrivate ? "?" : "") + "\(y + 1 - origin);\(x + 1)R") }
        case "c": if a == 0 && !isPrivate { reply("\u{1B}[?1;2c") }
        default: break
        }
    }

    private func reply(_ string: String) { onInput?(Data(string.utf8)) }

    private func color(_ value: Int32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: alpha)
    }
    private func mix(_ a: Int32, _ b: Int32, _ weight: Int32) -> Int32 {
        func component(_ shift: Int) -> Int32 {
            let left = (a >> shift) & 255
            let right = (b >> shift) & 255
            return ((left * (100 - weight) + right * weight) / 100) << shift
        }
        return component(16) | component(8) | component(0)
    }

    // Recolor at draw time, so scrollback and an active full-screen program
    // follow the window appearance without altering the underlying VT cells.
    private func lightInk(_ fg: Int32) -> Int32 {
        if let index = VTStyle.ansi.firstIndex(of: fg) { return Self.lightANSI[index] }
        let brightness = (3 * (fg >> 16) + 6 * ((fg >> 8) & 255) + (fg & 255)) / 10
        if brightness <= 113 { return fg }
        return mix(fg, 0x151A25, (brightness - 113) * 100 / (brightness - 26))
    }

    // Full-screen tools often use the brightest ANSI colours for entire
    // rows. Soften the rendered fill only, after applying reverse video.
    private func softenHighlight(_ fg: inout Int32, _ bg: inout Int32) {
        let peak = max(bg >> 16, (bg >> 8) & 255, bg & 255)
        guard peak > 108 else { return }
        let same = fg == bg
        bg = mix(bg, darkBackground, peak > 220 ? 78 : 72)
        if same {
            fg = bg
        } else {
            let brightness = (3 * (fg >> 16) + 6 * ((fg >> 8) & 255) + (fg & 255)) / 10
            if brightness < 177 {
                // Preserve coloured foregrounds while lifting dark text.
                let weight = (192 - brightness) * 100 / (235 - brightness)
                fg = mix(fg, 0xE7EDF5, weight)
            }
        }
    }
    private func cellRect(_ x: Int, _ y: Int, _ width: Int = 1) -> NSRect {
        NSRect(
            x: left + CGFloat(x) * cellWidth, y: top + CGFloat(y) * rowHeight,
            width: cellWidth * CGFloat(width), height: rowHeight)
    }

    // Shape one cell independently so kerning, ligatures and wide letterforms
    // never displace the column used for selection, the cursor or IME input.
    private func glyph(_ text: String, heavy: Bool) -> Glyph {
        let key = text.utf8.count == 1 ? Int(text.utf8.first!) + (heavy ? 128 : 0) : nil
        if let key, let cached = asciiGlyphs[key] { return cached }
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: heavy ? bold : regular, .ligature: 0,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        let line = CTLineCreateWithAttributedString(attributed)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let glyph = Glyph(line: line, ink: ink.isEmpty ? CGRect(origin: .zero, size: attributed.size()) : ink,
            advance: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        if let key { asciiGlyphs[key] = glyph }
        return glyph
    }

    private func paint(_ cell: VTCell, in rect: NSRect, context: CGContext) {
        if cell.text.isEmpty || cell.text == " " || cell.width == 0 { return }
        let shape = glyph(cell.text, heavy: cell.style.bold)
        let slant = CGAffineTransform(a: 1, b: 0, c: cell.style.italic ? 0.17 : 0, d: 1, tx: 0, ty: 0)
        let ink = shape.ink.applying(slant)
        let boxDrawing = cell.text.unicodeScalars.first.map { (0x2500...0x259F).contains($0.value) } ?? false
        // Letters keep the typeface's own bearings. Centering each ink
        // outline separately distorts punctuation and individual stems.
        let ascii = cell.text.utf8.count == 1
        let room = rect.width - (boxDrawing ? 0 : 0.5)
        let squeeze = ascii ? 1 : min(1, room / max(1, ink.width))
        let origin = ascii ? rect.minX + (rect.width - shape.advance) * 0.5 : rect.midX - ink.midX * squeeze
        let savedMatrix = context.textMatrix
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: origin, y: rect.minY + 13)
        context.scaleBy(x: squeeze, y: -1)
        context.textMatrix = slant
        CTLineDraw(shape.line, context)
        context.restoreGState()
        context.textMatrix = savedMatrix
    }

    override func draw(_ dirtyRect: NSRect) {
        let light = !DeskTheme.dark(effectiveAppearance)
        let background: Int32 = light ? 0xFCFDFE : darkBackground
        let foreground: Int32 = DeskType.terminalInk(light: light)
        color(background).setFill()
        dirtyRect.intersection(bounds).fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let base = historyCount - scrollOffset
        let stride = columns + 1
        let focused = window?.firstResponder === self
        for sy in 0..<rows {
            if !dirtyRect.intersects(cellRect(0, sy, columns)) { continue }
            let index = base + sy
            let line = row(index)
            let end = min(columns, line.cells.count)
            var x = 0
            while x < end {
                let start = x
                let cell = line.cells[x]
                let style = cell.style
                let sel = selected?.contains(index * stride + x) == true
                x += max(1, Int(cell.width))
                if cell.width == 1 {
                    while x < end {
                        let next = line.cells[x]
                        if next.width != 1 || next.style != style
                            || (selected?.contains(index * stride + x) == true) != sel
                        {
                            break
                        }
                        x += 1
                    }
                }
                let frame = cellRect(start, sy, x - start)
                var fg = style.fg == -1 ? foreground : style.fg
                var bg = style.bg == -1 ? background : style.bg
                if style.inverse { swap(&fg, &bg) }
                if sel {
                    fg = 0xFFFFFF
                    bg = 0x214C88
                } else if light {
                    let same = fg == bg
                    if bg != background { bg = mix(bg, background, 72) }
                    if same { fg = bg }
                    else if fg == background { fg = foreground }
                    else if fg != foreground { fg = lightInk(fg) }
                } else if mainPage != nil && bg != background {
                    softenHighlight(&fg, &bg)
                }
                if bg != background {
                    color(bg).setFill()
                    frame.fill()
                }
                if style.hidden { continue }
                color(fg, style.faint ? 0.68 : 1).setFill()
                for col in start..<min(x, end) {
                    let c = line.cells[col]
                    if c.width > 0 && c.text != " " {
                        paint(c, in: cellRect(col, sy, Int(c.width)), context: context)
                    }
                }
                if style.underline {
                    context.fill(CGRect(x: frame.minX, y: frame.minY + 15, width: frame.width, height: 1))
                }
                if style.strike {
                    context.fill(CGRect(x: frame.minX, y: frame.minY + 9, width: frame.width, height: 1))
                }
            }
        }

        if visibleCursor && page.y + scrollOffset < rows {
            let pos = cellRect(page.x, page.y + scrollOffset)
            let ink = color(light ? 0x195A9D : 0xBBD9FF, focused ? 0.98 : 0.6)
            if !marked.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: regular, .foregroundColor: ink, .underlineStyle: 1,
                    .backgroundColor: color(light ? 0xDCEAFE : 0x282E37),
                ]
                (marked as NSString).draw(at: pos.origin, withAttributes: attrs)
            } else if focused {
                ink.setFill()
                if cursorStyle == 3 || cursorStyle == 4 {
                    NSRect(x: pos.minX, y: pos.maxY - 2, width: cellWidth, height: 2).fill()
                } else if cursorStyle == 1 || cursorStyle == 2 {
                    ink.withAlphaComponent(0.50).setFill()
                    pos.fill()
                } else {
                    NSRect(x: floor(pos.minX), y: pos.minY + 1, width: 2, height: pos.height - 2).fill()
                }
            } else {
                ink.setStroke()
                NSBezierPath(rect: pos.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
        }
        if scrollOffset > 0 && historyCount > 0 {
            let height = max(16, bounds.height * CGFloat(rows) / CGFloat(historyCount + rows))
            let y = (bounds.height - height) * CGFloat(base) / CGFloat(historyCount)
            color(0x808897, 0.70).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: bounds.width - 8, y: y, width: 5, height: height),
                xRadius: 2.5, yRadius: 2.5
            ).fill()
        }
    }

    // Mouse selection is local. Escape sequences cannot trigger copy or paste.
    private func cursor(_ event: NSEvent) -> (Int, Int) {
        let p = convert(event.locationInWindow, from: nil)
        let x = min(columns, max(0, Int(((p.x - left) / cellWidth).rounded())))
        let y = min(rows - 1, max(0, Int((p.y - top) / rowHeight)))
        return (historyCount - scrollOffset + y, x)
    }

    override func mouseDown(with event: NSEvent) {
        focus()
        let (y, x) = cursor(event)
        let offset = y * (columns + 1)
        anchor = offset + x
        selected = nil
        if event.clickCount >= 3 {
            selected = offset..<(offset + columns)
        } else if event.clickCount == 2 {
            let line = row(y)
            let end = min(columns, line.cells.count)
            var start = min(end - 1, max(0, x))
            if start < 0 { return }
            if line.cells[start].text == " " && start > 0 { start -= 1 }
            var right = start
            while start > 0 && line.cells[start - 1].text != " " { start -= 1 }
            while right < end && line.cells[right].text != " " { right += 1 }
            selected = (offset + start)..<(offset + right)
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y < 0 { scrollOffset = min(historyCount, scrollOffset + 1) }
        if p.y > bounds.height { scrollOffset = max(0, scrollOffset - 1) }
        let (y, x) = cursor(event)
        let b = y * (columns + 1) + x
        selected = min(anchor, b)..<max(anchor, b)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        wheelRemainder += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 / rowHeight : 3)
        let n = Int(wheelRemainder)
        if n == 0 { return }
        wheelRemainder -= CGFloat(n)
        if mainPage != nil {
            let code = (appKeys ? "\u{1B}O" : "\u{1B}[") + (n > 0 ? "A" : "B")
            send(String(repeating: code, count: min(8, abs(n))))
        } else {
            scrollOffset = max(0, min(historyCount, scrollOffset + n))
            needsDisplay = true
        }
    }
    override func selectAll(_ sender: Any?) {
        selected = 0..<((historyCount + rows) * (columns + 1))
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = workMenu()
        for (title, sel) in [
            ("复制", #selector(copy(_:))), ("粘贴", #selector(paste(_:))), ("全选", #selector(selectAll(_:))),
        ] {
            let item = menu.addItem(withTitle: title, action: sel, keyEquivalent: "")
            item.target = self
        }
        return menu
    }
    @objc func copy(_ sender: Any?) { copySelection() }
    @objc func paste(_ sender: Any?) { pasteFromClipboard() }

    func copySelection() {
        guard let selected, !selected.isEmpty else { return }
        let text = contents(selected)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    func pasteFromClipboard() {
        guard let raw = NSPasteboard.general.string(forType: .string), !raw.isEmpty else { return }
        if raw.utf8.count > 1_048_576 {
            let alert = NSAlert()
            alert.messageText = "粘贴内容超过 1 MB"
            alert.informativeText = "请通过文件传输发送大段内容。"
            alert.addButton(withTitle: "好")
            styleDialog(alert)
            alert.runModal()
            return
        }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let text = String(
            normalized.unicodeScalars.filter {
                $0 == "\t" || $0 == "\n" || ($0.value >= 32 && !($0.value >= 127 && $0.value < 160))
            })
        if text.contains("\n") || text.contains("\t") {
            let alert = NSAlert()
            alert.messageText = "将多行或含制表符的文本粘贴到终端？"
            let preview = String(text.prefix(320)) + (text.count > 320 ? "…" : "")
            alert.informativeText = "换行可能立即执行命令，制表符可能触发补全。请确认内容。\n\n" + preview
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "粘贴")
            styleDialog(alert)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        focus()
        let payload = text.replacingOccurrences(of: "\n", with: "\r")
        send(bracketedPaste ? "\u{1B}[200~" + payload + "\u{1B}[201~" : payload)
    }

    private func send(_ payload: String) {
        guard !payload.isEmpty else { return }
        selected = nil
        scrollOffset = 0
        needsDisplay = true
        onInput?(Data(payload.utf8))
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        if !marked.isEmpty {
            interpretKeyEvents([event])
            return
        }
        let key = event.charactersIgnoringModifiers ?? ""
        let control = flags.contains(.control)
        let alt = flags.contains(.option)
        let shift = flags.contains(.shift)
        if control, let u = key.uppercased().unicodeScalars.first, u.value <= 127 {
            if u.value >= 64 && u.value <= 95 {
                send(String(Unicode.Scalar(u.value - 64)!))
                return
            }
            if u.value == 32 {
                send("\u{0}")
                return
            }
            if u.value == 63 {
                send("\u{7F}")
                return
            }
        }
        let mod = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (control ? 4 : 0)
        let arrow = mod == 1 ? (appKeys ? "\u{1B}O" : "\u{1B}[") : "\u{1B}[1;\(mod)"
        switch event.keyCode {
        case 36, 76: send(alt ? "\u{1B}\r" : "\r")
        case 48: send(shift ? "\u{1B}[Z" : "\t")
        case 51: send(alt ? "\u{1B}\u{7F}" : "\u{7F}")
        case 53: send("\u{1B}")
        case 117: send("\u{1B}[3~")
        case 123: send(alt && !control ? "\u{1B}b" : arrow + "D")
        case 124: send(alt && !control ? "\u{1B}f" : arrow + "C")
        case 125: send(arrow + "B")
        case 126: send(arrow + "A")
        case 115: send(arrow + "H")
        case 119: send(arrow + "F")
        case 116, 121:
            if shift {
                let step = max(1, rows - 1) * (event.keyCode == 116 ? 1 : -1)
                scrollOffset = min(historyCount, max(0, scrollOffset + step))
                needsDisplay = true
            } else {
                send(event.keyCode == 116 ? "\u{1B}[5~" : "\u{1B}[6~")
            }
        case 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111:
            let codes: [UInt16: String] = [
                122: "OP", 120: "OQ", 99: "OR", 118: "OS", 96: "[15~", 97: "[17~",
                98: "[18~", 100: "[19~", 101: "[20~", 109: "[21~", 103: "[23~", 111: "[24~",
            ]
            if let seq = codes[event.keyCode] { send("\u{1B}" + seq) }
        default:
            if control, let chars = event.characters, !chars.isEmpty {
                send(chars)
            } else {
                interpretKeyEvents([event])
            }
        }
    }

    // NSTextInputClient enables native composition, including Chinese input.
    private func unstyled(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }
    override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        unmarkText()
        send(unstyled(string))
    }
    override func doCommand(by selector: Selector) {
        switch NSStringFromSelector(selector) {
        case "insertNewline:", "insertLineBreak:": send("\r")
        case "insertTab:": send("\t")
        case "deleteBackward:": send("\u{7F}")
        case "cancelOperation:": if hasMarkedText() { unmarkText() } else { send("\u{1B}") }
        default: super.doCommand(by: selector)
        }
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = unstyled(string)
        markedSelection = selectedRange
        needsDisplay = true
    }
    func unmarkText() {
        marked = ""
        markedSelection = NSRange(location: 0, length: 0)
        needsDisplay = true
    }
    func selectedRange() -> NSRange { markedSelection }
    func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard !marked.isEmpty, range.location <= marked.utf16.count,
            range.length <= marked.utf16.count - range.location
        else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: (marked as NSString).substring(with: range))
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        actualRange?.pointee = range
        return window.convertToScreen(convert(cellRect(page.x, page.y + scrollOffset), to: nil))
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}
