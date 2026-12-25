import AppKit

typealias V = NSView
typealias C = NSColor
extension NSColor {
    convenience init(kd hex: Int, a: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: a)
    }
}
enum Ink {
    static let frame = DeskTheme.color(0x202125, 0xF4F5F7)
    static let surface = DeskTheme.color(0x1B1C20, 0xFAFBFD)
    static let paper = DeskTheme.color(0x16171A, 0xFFFFFF)
    static let edge = DeskTheme.color(0x34373F, 0xDADFE6)
    static let border = DeskTheme.color(0x101114, 0xCFD5DE)
    static var text = DeskTheme.color(DeskType.current.dark, DeskType.current.light)
    static let dim = DeskTheme.color(0xA3ABBA, 0x535F72)
    static let faint = DeskTheme.color(0x929CAC, 0x687286)
    static let blue = DeskTheme.color(0x659AF5, 0x306CC9)
    static let sky = DeskTheme.color(0x93BAFD, 0x1E5DB2)
    static let select = DeskTheme.color(0x2C3B53, 0xDCEAFF)
    static let hover = DeskTheme.color(0x32353C, 0xE4E8EF)
    static let green = DeskTheme.color(0x7BC6A4, 0x16694B)
    static let red = DeskTheme.color(0xEF938F, 0xAB3431)
    static let gold = DeskTheme.color(0xDFB77D, 0x895719)
    static let violet = DeskTheme.color(0xB1A7DF, 0x6D52AF)
    static let folder = DeskTheme.color(0x8499B6, 0x54789C)
    static let source = DeskTheme.color(0xF28C66, 0xAE4C23)
}
enum WorkType {
    static var body: NSFont { face(13) }
    static var heading: NSFont { face(13, .medium) }
    static var detail: NSFont { face(12) }
    static var figures: NSFont { face(12) }
}
func kdSymbol(_ symbol: String, _ size: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage? {
    NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(
        .init(pointSize: size, weight: weight))
}
@discardableResult func label(
    _ str: String, _ size: CGFloat = 12, _ color: C = Ink.text, _ weight: NSFont.Weight = .regular
) -> NSTextField {
    let l = NSTextField(labelWithString: str)
    l.font = face(size, weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    l.maximumNumberOfLines = 1
    return l
}
extension NSView {
    func place(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        let r = NSRect(x: round(x), y: round(y), width: max(0, round(w)), height: max(0, round(h)))
        if frame != r { frame = r }
    }
    func add(_ vs: V...) { vs.forEach { addSubview($0) } }
    func shade(_ color: C, _ radius: CGFloat = 0) {
        wantsLayer = true
        kdBackground(color)
        layer?.cornerRadius = radius
    }
    var W: CGFloat { bounds.width }
    var H: CGFloat { bounds.height }
}
class Deck: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        kdUpdateColors()
    }
    override var isFlipped: Bool { true }
    var arrange: ((CGFloat, CGFloat) -> Void)?
    init(_ bg: C = Ink.frame) {
        super.init(frame: .zero)
        clipsToBounds = true
        shade(bg)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        arrange?(W, H)
    }
}
func drawString(
    _ s: String, in rect: NSRect, font: NSFont, color: C, align: NSTextAlignment = .left,
    clip: NSLineBreakMode = .byTruncatingTail
) {
    let para = NSMutableParagraphStyle()
    para.alignment = align
    para.lineBreakMode = clip
    let ht = ceil(font.pointSize * 1.35)
    let r = NSRect(x: rect.minX, y: round(rect.midY - ht / 2), width: max(1, rect.width), height: ht + 2)
    (s as NSString).draw(in: r, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
}
func drawIcon(_ name: String, in rect: NSRect, tint: C, weight: NSFont.Weight = .regular) {
    guard let img = kdSymbol(name, rect.height * 0.83, weight: weight) else { return }
    let k = min(rect.width / img.size.width, rect.height / img.size.height)
    let r = NSRect(
        x: round(rect.midX - img.size.width * k / 2), y: round(rect.midY - img.size.height * k / 2),
        width: img.size.width * k, height: img.size.height * k)
    guard let cg = NSGraphicsContext.current?.cgContext else { return }
    cg.saveGState()
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    tint.setFill()
    r.fill(using: .sourceAtop)
    cg.endTransparencyLayer()
    cg.restoreGState()
}
final class Tool: NSButton {
    var actionBlock: (() -> Void)?
    var iconName: String { didSet { needsDisplay = true } }
    var color: C { didSet { needsDisplay = true } }
    var textColor: C? { didSet { needsDisplay = true } }
    var showsActiveFill = true
    var clipping: NSLineBreakMode = .byTruncatingTail
    var bg: C? { didSet { needsDisplay = true } }
    var tail: String? { didSet { needsDisplay = true } }
    var active = false { didSet { needsDisplay = true } }
    var tracking: NSTrackingArea?
    var hovered = false { didSet { needsDisplay = true } }
    var iconSize: CGFloat = 16
    var f = WorkType.body {
        didSet {
            font = f
            needsDisplay = true
        }
    }
    var alignLeft = false
    var rounded: CGFloat = 5
    var pad: CGFloat = 8
    var text: String {
        get { title }
        set {
            title = newValue
            needsDisplay = true
        }
    }
    init(
        _ icon: String = "", _ name: String = "", _ tip: String = "", _ tint: C = Ink.dim, _ fn: (() -> Void)? = nil
    ) {
        self.iconName = icon
        self.color = tint
        self.actionBlock = fn
        super.init(frame: .zero)
        font = f
        title = name
        toolTip = tip.isEmpty ? name : tip
        setAccessibilityLabel(toolTip ?? name)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(fired)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func fired() { actionBlock?() }
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        if let tr = tracking { removeTrackingArea(tr) }
        tracking = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self,
            userInfo: nil)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirty: NSRect) {
        let high = isEnabled && (hovered || isHighlighted)
        if let b = active && showsActiveFill
            ? Ink.select : (high ? (bg?.blended(withFraction: 0.11, of: .white) ?? Ink.hover) : bg)
        {
            b.withAlphaComponent(isEnabled ? 1 : 0.42).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: rounded, yRadius: rounded).fill()
        }
        let tint = (isEnabled ? (active ? Ink.sky : color) : color.withAlphaComponent(0.38))
        let tc = (textColor ?? tint).withAlphaComponent(isEnabled ? 1 : 0.42)
        let iconW: CGFloat = iconName.isEmpty ? 0 : iconSize
        let cap = tail == nil ? 0 : CGFloat(18)
        let offset: CGFloat = iconW > 0 && !title.isEmpty ? 6 : 0
        let tw = ceil((title as NSString).size(withAttributes: [.font: f]).width)
        let x = alignLeft ? pad : max(0, round((W - iconW - tw - offset - cap) / 2))
        if iconW > 0 {
            drawIcon(iconName, in: NSRect(x: x, y: (H - iconW) / 2, width: iconW, height: iconW), tint: tint)
        }
        if !title.isEmpty {
            drawString(
                title,
                in: NSRect(
                    x: x + iconW + offset, y: 0,
                    width: max(1, W - x - iconW - offset - cap - (alignLeft ? pad : 0)), height: H), font: f,
                color: tc, clip: clipping)
        }
        if let t = tail {
            drawIcon(t, in: NSRect(x: W - 17, y: (H - 11) / 2, width: 11, height: 11), tint: Ink.dim)
        }
    }
}
final class MenuCommand: NSMenuItem {
    var run: () -> Void
    init(_ title: String, _ key: String = "", icon: String = "", _ handler: @escaping () -> Void) {
        run = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        if !icon.isEmpty { image = kdSymbol(icon) }
    }
    @objc func fire() { run() }
    required init(coder: NSCoder) { fatalError() }
}
extension NSMenu {
    @discardableResult func option(_ title: String, _ icon: String = "", _ fn: @escaping () -> Void) -> NSMenuItem {
        let i = MenuCommand(title, icon: icon, fn)
        addItem(i)
        return i
    }
    func pop(_ v: NSView) { popUp(positioning: nil, at: NSPoint(x: 0, y: v.isFlipped ? v.H + 4 : -4), in: v) }
}
final class Handle: Deck {
    let vertical: Bool
    var move: ((CGFloat) -> Void)?
    var resetSize: (() -> Void)?
    private var area: NSTrackingArea?
    let divider = Deck(Ink.border)
    init(_ vertical: Bool) {
        self.vertical = vertical
        super.init(.clear)
        add(divider)
        toolTip = "拖动调整大小，双击恢复默认尺寸"
        arrange = { [divider] w, h in
            if vertical { divider.place(w / 2 - 0.5, 0, 1, h) } else { divider.place(0, h / 2 - 0.5, w, 1) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return self
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { resetSize?() } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let prior = area { removeTrackingArea(prior) }
        let next = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self,
            userInfo: nil)
        addTrackingArea(next)
        area = next
    }
    override func mouseEntered(with e: NSEvent) { divider.shade(Ink.blue) }
    override func mouseExited(with e: NSEvent) { divider.shade(Ink.border) }
    override func mouseDragged(with event: NSEvent) { move?(vertical ? event.deltaX : event.deltaY) }
}
func ask(_ title: String, _ body: String, _ buttons: [String] = ["好"], danger: Bool = false) -> Int {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = body
    a.alertStyle = danger ? .warning : .informational
    for s in buttons { a.addButton(withTitle: s) }
    if danger && buttons.count > 1 {
        a.buttons[0].hasDestructiveAction = true
        a.buttons[0].keyEquivalent = ""
        a.buttons[1].keyEquivalent = "\r"
    }
    if buttons.count > 1 && !danger { a.buttons[1].keyEquivalent = "\u{1b}" }
    styleDialog(a)
    return a.runModal().rawValue - 1000
}
func inputText(_ question: String, _ initial: String = "", help: String = "", ok: String = "确定") -> String? {
    let a = NSAlert()
    a.messageText = question
    a.informativeText = help
    let f = NSTextField(string: initial)
    f.font = WorkType.body
    f.frame = NSRect(x: 0, y: 0, width: 390, height: 25)
    f.lineBreakMode = .byTruncatingMiddle
    a.accessoryView = f
    a.window.initialFirstResponder = f
    a.addButton(withTitle: ok)
    a.addButton(withTitle: "取消")
    styleDialog(a)
    return a.runModal() == .alertFirstButtonReturn ? f.stringValue : nil
}
func copyValue(_ s: String) {
    let p = NSPasteboard.general
    p.clearContents()
    p.setString(s, forType: .string)
}
let kdFM = FileManager.default
func mergePath(_ path: String, _ name: String) -> String { (path == "/" ? "/" : path + "/") + name }
func parentOf(_ path: String) -> String {
    let p = (path as NSString).deletingLastPathComponent
    return p.isEmpty ? "/" : p
}
func leaf(_ path: String) -> String { (path as NSString).lastPathComponent }
func validName(_ name: String) -> Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".."
        && !name.contains("/") && !name.contains("\0")
}
func formatBytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
struct KError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}
func kdAsync(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }
