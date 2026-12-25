import AppKit

private enum EditorInk {
    static let background = DeskTheme.color(0x16171A, 0xFFFFFF)
    static var text:NSColor { Ink.text }
    static let keyword = DeskTheme.color(0xE6A078, 0x9F4017)
    static let literal = DeskTheme.color(0x93C69C, 0x23642D)
    static let identifier = DeskTheme.color(0x85B8FA, 0x1D5DA4)
    static let comment = DeskTheme.color(0x8A929E, 0x647080)
    static let numeric = DeskTheme.color(0x6EC0C5, 0x006976)
    static let annotation = DeskTheme.color(0xC5A0DD, 0x713C9B)
    static let active = DeskTheme.color(0x22262E, 0xF1F5FC)
    static let gutter = DeskTheme.color(0x818B9A, 0x667186)
    static let caret = DeskTheme.color(0xDFE1E5, 0x1D2537)
    static let divider = DeskTheme.color(0x2C3038, 0xE3E7ED)
    static var font:NSFont {codeFace(14)}
    static var rulerFont:NSFont {codeFace(12)}
    static let lineGap: CGFloat = 5
}

// Offsets use UTF-16 just like NSTextStorage. Maintain the index across edits,
// re-parsing the adjacent lines too in case the edit joins or breaks a CRLF.
private struct EditorLines {
    var first = [0]
    var length = 0

    func line(at offset: Int) -> Int {
        var low = 0
        var high = first.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if first[mid] <= offset { low = mid } else { high = mid }
        }
        return low
    }

    mutating func update(_ string: NSString, edited: NSRange? = nil, change: Int = 0) {
        let oldCount = first.count
        var start = 0
        var stop = oldCount
        if let edited, edited.location != NSNotFound, length + change == string.length {
            start = max(0, line(at: edited.location) - 1)
            stop = min(oldCount, line(at: NSMaxRange(edited) - change) + 2)
        }
        let limit = stop == oldCount ? string.length : first[stop] + change
        var cursor = first[start]
        var ends: [Int] = []
        while cursor < limit {
            var next = cursor
            var contentEnd = cursor
            string.getLineStart(
                nil, end: &next, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            guard next > cursor else { break }
            if next < limit || (stop == oldCount && next == limit && next > contentEnd) {
                ends.append(next)
            }
            cursor = next
        }
        if change != 0 {
            for i in stop..<oldCount { first[i] += change }
        }
        first.replaceSubrange((start + 1)..<stop, with: ends)
        length = string.length
    }
}

// Color only temporary layout attributes. Undo, copied plain text and saved
// file contents remain independent of highlighting and selection decorations.
private final class EditorSyntax {
    private var pattern: NSRegularExpression?
    private var colors: [NSColor] = []
    private(set) var indent = "    "
    private(set) var python = false

    init(_ name: String) {
        let lower = (name as NSString).lastPathComponent.lowercased()
        let ext =
            lower == "makefile"
            ? "mk"
            : (lower.hasPrefix(".") && !lower.dropFirst().contains(".")
                ? String(lower.dropFirst()) : (lower as NSString).pathExtension)
        var rules: [(String, NSColor)] = []
        func add(_ regex: String, _ color: NSColor) { rules.append((regex, color)) }
        func words(_ list: String) {
            add(#"\b(?:"# + list.split(separator: " ").joined(separator: "|") + #")\b"#, EditorInk.keyword)
        }
        let quote = #"(?:\x22(?:\\.|[^\x22\\\r\n])*\x22?|'(?:\\.|[^'\\\r\n])*'?)"#
        let hash = #"#[^\r\n]*"#
        let call = #"(?<![\p{L}\p{N}_$])[\p{L}_$][\p{L}\p{N}_$]*(?=\h*\()"#
        let numbers = #"\b(?:0[xX][0-9a-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[Ee][+-]?\d+)?)\b"#
        let key = #"(?:\x22(?:\\.|[^\x22\\\r\n])*\x22|(?<![\p{L}\p{N}_.-])[\p{L}_][\p{L}\p{N}_.-]*)(?=[ \t]*:)"#
        var code = true
        switch ext {
        case "py", "pyw", "pyi":
            python = true
            add(hash, EditorInk.comment)
            add(#"(?s:\x22{3}.*?\x22{3}|'{3}.*?'{3})"#, EditorInk.literal)
            add(#"@[\w.]+"#, EditorInk.annotation)
            words(
                "and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield"
            )
        case "r", "rmd", "rprofile", "rscript":
            indent = "  "
            add(hash, EditorInk.comment)
            add(#"<-|->|\|>|%[^%\r\n]*%"#, EditorInk.keyword)
            words("function if else while repeat for in next break return TRUE FALSE NULL NA Inf NaN T F")
        case "sh", "bash", "zsh", "ksh", "slurm", "sbatch", "pbs", "command", "bashrc", "zshrc", "fish", "mk",
            "env", "profile", "bsub":
            indent = lower == "makefile" || ext == "mk" ? "\t" : "    "
            add(#"^\h*#(?:!|SBATCH\b|PBS\b)[^\r\n]*"#, EditorInk.annotation)
            add(hash, EditorInk.comment)
            add(#"\$(?:\{[^}\r\n]*\}|[\w@#*?$!]+)"#, EditorInk.annotation)
            add(#"(?<!\w)--?[a-zA-Z][\w-]*"#, EditorInk.numeric)
            words(
                "if then else elif fi for while in do done case esac function return export local readonly set unset source break continue exit"
            )
            add(
                #"\b(?:echo|printf|cd|mkdir|rm|cp|mv|cat|sed|grep|awk|find|sort|cut|tr|python3?|Rscript|ssh|srun|squeue|sbatch|scancel|sacct|module|conda|bash|zsh|rsync)\b"#,
                EditorInk.identifier)
        case "swift", "java", "kt", "kts", "js", "ts", "jsx", "tsx", "mjs", "cjs", "go", "rs", "c", "cpp", "h",
            "hpp", "cs", "scala":
            if ["js", "jsx", "mjs", "ts", "tsx"].contains(ext) { indent = "  " }
            add(#"//[^\r\n]*|(?s:/\*.*?\*/)"#, EditorInk.comment)
            add(#"`[^`]*`"#, EditorInk.literal)
            add(#"@[\w.]+"#, EditorInk.annotation)
            words(
                "abstract actor as async await break case catch class const continue default defer delete do else enum export extends extension false final finally for func function guard if implements import in instanceof interface internal is let match namespace new nil null of open override package private protected protocol public return self static struct super switch this throw throws true try type typealias typeof undefined var void where while yield"
            )
            add(#"\b[A-Z][\w$]*\b"#, EditorInk.annotation)
        case "md", "markdown", "mdown", "qmd":
            code = false
            indent = "  "
            add(#"(?s:`{3}.*?`{3})|`[^`\r\n]*`"#, EditorInk.literal)
            add(#"^\h*#{1,6}\h+[^\r\n]*"#, EditorInk.identifier)
            add(#"\[[^\]\r\n]*\]\([^\)\r\n]*\)|https?://[^\s]+"#, EditorInk.numeric)
            add(#"\*\*[^*\r\n]+\*\*|__[^_\r\n]+__"#, EditorInk.keyword)
            add(#"^\h*(?:[-+*>]|\d+\.)\h+"#, EditorInk.annotation)
        case "json", "jsonl", "jsonc", "yaml", "yml", "toml", "ini", "ipynb":
            indent = "  "
            if ext == "jsonc" { add(#"//[^\r\n]*|(?s:/\*.*?\*/)"#, EditorInk.comment) }
            if ["yaml", "yml", "toml", "ini"].contains(ext) { add(hash, EditorInk.comment) }
            add(key, EditorInk.identifier)
            add(#"^[\w.-]+(?=\h*=)"#, EditorInk.identifier)
            words("true false null True False None yes no")
        case "fa", "fna", "fasta", "faa":
            code = false
            add(#"^>[^\r\n]+"#, EditorInk.identifier)
            add(#"^;[^\r\n]*"#, EditorInk.comment)
        case "gff", "gff3", "gtf", "bed", "vcf", "sam", "tsv":
            code = false
            indent = "\t"
            add(#"^(?:#|@)[^\r\n]*"#, EditorInk.comment)
            add(#"^[^\t\r\n]+(?=\t)"#, EditorInk.identifier)
            add(#"(?:^|\t)\d+(?=\t|$)"#, EditorInk.numeric)
        default:
            return
        }
        if code {
            add(quote, EditorInk.literal)
            add(call, EditorInk.identifier)
            add(numbers, EditorInk.numeric)
        }
        colors = rules.map { $0.1 }
        pattern = try? NSRegularExpression(
            pattern: rules.map { "(" + $0.0 + ")" }.joined(separator: "|"),
            options: [.anchorsMatchLines])
    }

    func paint(_ view: NSTextView, range: NSRange) {
        guard let layout = view.layoutManager, let storage = view.textStorage, range.length > 0 else { return }
        guard let pattern, storage.length <= 600_000, range.length <= 120_000 else { return }
        var hits = 0
        pattern.enumerateMatches(in: storage.string, range: range) { [self] match, _, stop in
            guard let match else { return }
            for i in colors.indices where match.range(at: i + 1).location != NSNotFound {
                layout.addTemporaryAttribute(.foregroundColor, value: colors[i], forCharacterRange: match.range)
                break
            }
            hits += 1
            if hits >= 10_000 { stop.pointee = true }
        }
    }
}

private final class EditorTextView: NSTextView {
    var indent = "    "
    var python = false
    var newline = "\n"

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let manager = layoutManager, let storage = textStorage else { return }
        let pos = selectedRange().location
        guard pos <= storage.length else { return }
        var line: NSRect
        if pos == storage.length && manager.extraLineFragmentTextContainer != nil {
            line = manager.extraLineFragmentRect
        } else if storage.length > 0 {
            let glyph = manager.glyphIndexForCharacter(at: min(storage.length - 1, pos))
            line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        } else {
            line = NSRect(
                x: 0, y: 0, width: 1, height: manager.defaultLineHeight(for: EditorInk.font) + EditorInk.lineGap)
        }
        let fill = NSRect(
            x: 0, y: line.minY + textContainerOrigin.y,
            width: bounds.width, height: line.height
        ).intersection(rect)
        if !fill.isEmpty {
            EditorInk.active.setFill()
            fill.fill()
        }
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable, let raw = textStorage?.mutableString, !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        let selection = selectedRange()
        let start = raw.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let before = raw.substring(with: NSRange(location: start, length: selection.location - start))
        let trimmed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let nested =
            trimmed.hasSuffix("{") || trimmed.hasSuffix("[") || trimmed.hasSuffix("(")
            || (python && trimmed.hasSuffix(":"))
        let prefix = String(before.prefix { $0 == " " || $0 == "\t" })
        insertText(newline + prefix + (nested ? indent : ""), replacementRange: selection)
    }

    override func insertTab(_ sender: Any?) {
        guard isEditable, let raw = textStorage?.mutableString, !hasMarkedText() else {
            super.insertTab(sender)
            return
        }
        let selection = selectedRange()
        if selection.length > 0 {
            shiftLines(right: true)
        } else {
            let col = selection.location - raw.lineRange(for: selection).location
            insertText(String(indent.dropFirst(col % indent.count)), replacementRange: selection)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else {
            super.insertBacktab(sender)
            return
        }
        shiftLines(right: false)
    }

    private func shiftLines(right: Bool) {
        guard let raw = textStorage?.mutableString else { return }
        let sel = selectedRange()
        let region = raw.lineRange(for: sel)
        let end = NSMaxRange(region)
        var pos = region.location
        var value = ""
        while pos < end {
            let row = raw.lineRange(for: NSRange(location: pos, length: 0))
            let line = raw.substring(with: row)
            if right {
                value += indent + line
            } else {
                let trim = line.hasPrefix("\t") ? 1 : line.prefix(indent.count).prefix { $0 == " " }.count
                value += String(line.dropFirst(trim))
            }
            pos = NSMaxRange(row)
        }
        let count = value.utf16.count
        guard count != region.length else { return }
        insertText(value, replacementRange: region)
        if sel.length == 0 {
            setSelectedRange(
                NSRange(location: max(region.location, sel.location + count - region.length), length: 0))
        } else {
            setSelectedRange(NSRange(location: region.location, length: count))
        }
    }
}

private final class EditorMargin: NSView {
    weak var owner: CodeEditor?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        EditorInk.background.setFill()
        dirtyRect.intersection(bounds).fill()
        owner?.paintLines(self)
    }
    override func mouseDown(with event: NSEvent) {
        owner?.selectLine(from: self, at: convert(event.locationInWindow, from: nil))
    }
}

final class CodeEditor: NSView, NSTextViewDelegate, NSTextStorageDelegate {
    var onChange: ((String) -> Void)?
    var dataChanged: (() -> Void)?
    var prepareText: (() -> Bool)?
    var sharedHistory: UndoManager { history }
    var onCursor: ((Int, Int) -> Void)?

    private let document = NSTextStorage()
    private let textView: EditorTextView
    private let margin = EditorMargin()
    let scroll = StreamScroll()
    weak var stream: PageEditor?
    var firstLine = 1 {
        didSet {syncSizer();syncSelection()}
    }
    var continues = false
    var lineCount: Int { lines.first.count }
    var selectedLine: Int {firstLine + lines.line(at: selectedRange.location)}
    var isComposing: Bool {textView.hasMarkedText()}
    func offsetForLine(_ global:Int) -> Int {
        lines.first[max(0,min(global-firstLine,lines.first.count-1))]
    }
    func lineAtOffset(_ offset:Int)->Int {firstLine + lines.line(at: offset)}
    private func lineY(_ pos:Int) -> CGFloat {
        guard let manager = textView.layoutManager, document.length>0 else {return 0}
        let idx=min(max(0,pos),document.length-1)
        let glyph=manager.glyphIndexForCharacter(at:idx)
        return manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil).minY+textView.textContainerOrigin.y
    }
    var contentAnchor:(line:Int,delta:CGFloat) {
        let top=scroll.contentView.bounds.minY
        let index=textView.characterIndexForInsertion(at:NSPoint(x:textView.textContainerOrigin.x+1,y:top+1))
        let local=lines.line(at:min(max(0,index),document.length))
        return (firstLine+local,top-lineY(lines.first[local]))
    }
    func placeAnchor(line:Int,delta:CGFloat,origin:NSPoint,selection:NSRange) {
        let start=offsetForLine(line)
        let clamped=min(document.length,max(0,selection.location))
        textView.setSelectedRange(NSRange(location:clamped,length:min(document.length-clamped,selection.length)))
        let y=lineY(start)+delta
        let clip=scroll.contentView
        var b=clip.bounds; b.origin=NSPoint(x:origin.x,y:y)
        clip.scroll(to:clip.constrainBoundsRect(b).origin)
        scroll.reflectScrolledClipView(clip)
        margin.needsDisplay=true
    }
    func reveal(_ range:NSRange) {
        selectedRange=range
        guard !isHidden else {return}
        let y=lineY(range.location)
        var clip=scroll.contentView.bounds
        clip.origin.y=max(0,y-clip.height*0.3)
        scroll.contentView.scroll(to:scroll.contentView.constrainBoundsRect(clip).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    func refreshTypography() {
        let style = (textView.defaultParagraphStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.defaultTabInterval = ("    " as NSString).size(withAttributes:[.font:EditorInk.font]).width
        format[.font]=EditorInk.font
        format[.foregroundColor]=EditorInk.text
        format[.paragraphStyle]=style
        let previous=loading
        loading=true
        textView.defaultParagraphStyle=style
        textView.font=EditorInk.font
        textView.textColor=EditorInk.text
        if document.length>0 {document.addAttributes(format,range:NSRange(location:0,length:document.length))}
        textView.typingAttributes=format
        loading=previous
        syncSizer()
        refreshColors()
    }
    private let history = UndoManager()
    private var marginWidth: NSLayoutConstraint!
    private var lines = EditorLines()
    private var syntax = EditorSyntax("")
    private var loading = false
    private var painted: NSRange?
    private var scheduled: DispatchWorkItem?
    private var format: [NSAttributedString.Key: Any] = [:]
    private var previousLine = -1

    var text: String {
        get { document.string }
        set {
            loading = true
            textView.unmarkText()
            textView.breakUndoCoalescing()
            history.removeAllActions()
            document.setAttributedString(NSAttributedString(string: newValue, attributes: format))
            textView.typingAttributes = format
            let prefix = newValue.prefix(8192)
            textView.newline = prefix.first { $0 == "\r\n" || $0 == "\r" || $0 == "\n" }.map(String.init) ?? "\n"
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scroll(.zero)
            loading = false
            syncSizer()
            syncSelection()
            refreshColors()
        }
    }

    var isReadOnly: Bool {
        get { !textView.isEditable }
        set { textView.isEditable = !newValue }
    }

    var selectedRange: NSRange {
        get { textView.selectedRange() }
        set {
            let location = min(max(newValue.location, 0), document.length)
            let range = NSRange(
                location: location, length: min(max(newValue.length, 0), document.length - location))
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
        }
    }

    var selectedText: String { document.mutableString.substring(with: selectedRange) }

    convenience init() { self.init(frame: .zero) }

    override init(frame: NSRect) {
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        document.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 10_000_000, height: 100_000_000))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 80), textContainer: container)
        super.init(frame: frame)
        history.levelsOfUndo = 160
        wantsLayer = true
        kdBackground(EditorInk.background)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.backgroundColor = EditorInk.background
        scroll.automaticallyAdjustsContentInsets = false
        scroll.findBarPosition = .aboveContent
        margin.owner = self
        margin.clipsToBounds = true
        clipsToBounds = true
        for v in [margin as NSView, scroll] {
            addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        marginWidth = margin.widthAnchor.constraint(equalToConstant: 48)
        NSLayoutConstraint.activate([
            margin.leadingAnchor.constraint(equalTo: leadingAnchor),
            margin.topAnchor.constraint(equalTo: topAnchor),
            margin.bottomAnchor.constraint(equalTo: bottomAnchor), marginWidth,
            scroll.leadingAnchor.constraint(equalTo: margin.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: 10_000_000, height: 100_000_000)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isGrammarCheckingEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = EditorInk.font
        textView.textColor = EditorInk.text
        textView.backgroundColor = EditorInk.background
        textView.insertionPointColor = EditorInk.caret
        textView.selectedTextAttributes = [
            .backgroundColor: DeskTheme.color(0x214283, 0xC5DCFF), .foregroundColor: EditorInk.caret,
        ]
        textView.textContainerInset = NSSize(width: 15, height: 14)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = EditorInk.lineGap
        paragraph.minimumLineHeight = 18
        paragraph.tabStops = []
        paragraph.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: EditorInk.font]).width
        textView.defaultParagraphStyle = paragraph
        format = [
            .font: EditorInk.font, .foregroundColor: EditorInk.text, .paragraphStyle: paragraph, .ligature: 0,
        ]
        textView.typingAttributes = format
        textView.delegate = self
        document.delegate = self
        scroll.documentView = textView
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewportChanged),
            name: NSView.frameDidChangeNotification, object: scroll.contentView)
    }
    required init?(coder: NSCoder) { fatalError("CodeEditor uses programmatic layout") }

    func configure(fileName: String) {
        syntax = EditorSyntax(fileName)
        textView.indent = syntax.indent
        textView.python = syntax.python
        refreshColors()
    }

    func insertSnippet(_ text: String) {
        guard !isReadOnly, prepareText?() != false else { return }
        focusEditor()
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    func focusEditor() {
        if prepareText?() != false { window?.makeFirstResponder(textView) }
    }

    /// Apply a grid edit to the same storage and undo stack used by text mode.
    /// Replace just the changed range so one edit doesn't capture the entire file.
    func replaceFromGrid(_ value: String) -> Bool {
        guard !isReadOnly else { return false }
        let source = Array(document.string.utf8), target = Array(value.utf8)
        var start = 0, suffix = 0
        while start < min(source.count,target.count) && source[start] == target[start] { start += 1 }
        if start == source.count && start == target.count { return true }
        while start > 0 && start < source.count && source[start] & 0xc0 == 0x80 { start -= 1 }
        while suffix < min(source.count,target.count) - start &&
            source[source.count-1-suffix] == target[target.count-1-suffix] { suffix += 1 }
        while suffix > 0 && source[source.count-suffix] & 0xc0 == 0x80 { suffix -= 1 }
        let lo = String(decoding:source[..<start],as:UTF8.self).utf16.count
        let count = String(decoding:source[start..<(source.count-suffix)],as:UTF8.self).utf16.count
        let updated = String(decoding:target[start..<(target.count-suffix)],as:UTF8.self)
        let span = NSRange(location:lo,length:count)
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in:span,replacementString:updated) else { return false }
        document.replaceCharacters(in:span,with:updated)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        history.setActionName("修改数据")
        return true
    }

    func showFind() { if let stream {stream.findText()} else {find(.showFindInterface)} }
    func findNext(_ backwards: Bool) {
        if let stream { stream.findNext(backwards) }
        else { find(backwards ? .previousMatch : .nextMatch) }
    }
    func showReplace() { find(.showReplaceInterface) }
    private func find(_ action: NSTextFinder.Action) {
        focusEditor()
        let command = NSMenuItem()
        command.tag = Int(action.rawValue)
        textView.performTextFinderAction(command)
    }

    func jump(line: Int) {
        if let stream { stream.jump(line); return }
        guard prepareText?() != false else { return }
        let index = min(max(1, line), lines.first.count) - 1
        selectedRange = NSRange(location: lines.first[index], length: 0)
        focusEditor()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { history }

    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        lines.update(textStorage.mutableString, edited: loading ? nil : editedRange, change: delta)
    }

    func textDidChange(_ notification: Notification) {
        guard !loading else { return }
        syncSizer()
        syncSelection()
        scheduleColors()
        onChange?(document.string)
        dataChanged?()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if !loading { syncSelection() }
    }

    private func syncSelection() {
        let pos = min(selectedRange.location, document.length)
        let line = lines.line(at: pos)
        if previousLine != line {
            margin.needsDisplay = true
            textView.setNeedsDisplay(textView.visibleRect)
            previousLine = line
        }
        onCursor?(firstLine + line, pos - lines.first[line] + 1)
    }

    private func syncSizer() {
        marginWidth.constant = max(47, CGFloat(String(firstLine+lines.first.count).count) * EditorInk.rulerFont.pointSize * 0.68 + 25)
        margin.needsDisplay = true
    }

    @objc private func viewportChanged(_ sender: Notification) {
        let size = scroll.contentSize
        if size != textView.minSize {
            textView.minSize = size
            if textView.frame.width < size.width || textView.frame.height < size.height {
                textView.setFrameSize(
                    NSSize(
                        width: max(size.width, textView.frame.width),
                        height: max(size.height, textView.frame.height)))
            }
        }
        margin.needsDisplay = true
        if !loading && document.length > 30_000 && document.length <= 600_000 {
            scheduleColors()
        }
    }

    private func scheduleColors() {
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshColors() }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(65), execute: work)
    }

    private func visibleCharacters() -> NSRange {
        guard let layout = textView.layoutManager, let container = textView.textContainer else {
            return NSRange(location: 0, length: 0)
        }
        let point = textView.textContainerOrigin
        let rect = textView.visibleRect.offsetBy(dx: -point.x, dy: -point.y)
        let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
        return layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    private func refreshColors() {
        scheduled?.cancel()
        scheduled = nil
        if painted != nil, document.length > 0 {
            textView.layoutManager?.removeTemporaryAttribute(
                .foregroundColor, forCharacterRange: NSRange(location: 0, length: document.length))
        }
        painted = nil
        guard document.length > 0, document.length <= 600_000 else { return }
        var area = NSRange(location: 0, length: document.length)
        if document.length > 30_000 {
            let visible = visibleCharacters()
            let start = max(0, lines.line(at: visible.location) - 60)
            let end = min(lines.first.count, lines.line(at: NSMaxRange(visible)) + 61)
            let limit = end == lines.first.count ? document.length : lines.first[end]
            area = NSRange(location: lines.first[start], length: limit - lines.first[start])
        }
        syntax.paint(textView, range: area)
        painted = area
    }

    fileprivate func paintLines(_ target: NSView) {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let visible = target.convert(scroll.contentView.bounds, from: scroll.contentView)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSRect(x: 0, y: visible.minY, width: target.bounds.width, height: visible.height).clip()
        let point = textView.textContainerOrigin
        let glyphs = layout.glyphRange(
            forBoundingRect: textView.visibleRect.offsetBy(dx: -point.x, dy: -point.y), in: container)
        let activeLine = lines.line(at: selectedRange.location)
        func draw(_ index: Int, _ frame: NSRect) {
            let selected = index == activeLine
            let y = target.convert(NSPoint(x: 0, y: point.y + frame.origin.y), from: textView).y
            if selected {
                EditorInk.active.setFill()
                NSRect(x: 0, y: y, width: target.bounds.width, height: frame.height).fill()
            }
            let attr: [NSAttributedString.Key: Any] = [
                .font: EditorInk.rulerFont,
                .foregroundColor: selected ? EditorInk.caret : EditorInk.gutter,
            ]
            let number = String(firstLine + index) as NSString
            number.draw(
                at: NSPoint(x: round(target.bounds.maxX - 13 - number.size(withAttributes: attr).width), y: y + 2),
                withAttributes: attr)
        }
        layout.enumerateLineFragments(forGlyphRange: glyphs) { [self] frame, _, _, range, _ in
            guard range.length > 0 else { return }
            let offset = layout.characterIndexForGlyph(at: range.location)
            let index = lines.line(at: offset)
            if lines.first[index] == offset { draw(index, frame) }
        }
        if !continues && layout.extraLineFragmentTextContainer != nil && lines.first.last == document.length {
            draw(lines.first.count - 1, layout.extraLineFragmentRect)
        } else if document.length == 0 {
            draw(0, .zero)
        }
        EditorInk.divider.setFill()
        NSRect(x: target.bounds.maxX - 1, y: visible.minY, width: 1, height: visible.height).fill()
    }

    fileprivate func selectLine(from target: NSView, at point: NSPoint) {
        let p = textView.convert(point, from: target)
        let offset = min(
            document.length,
            textView.characterIndexForInsertion(at: NSPoint(x: textView.textContainerOrigin.x, y: p.y)))
        let line = lines.line(at: offset)
        let end = line + 1 < lines.first.count ? lines.first[line + 1] : document.length
        selectedRange = NSRange(location: lines.first[line], length: end - lines.first[line])
        focusEditor()
    }
}
