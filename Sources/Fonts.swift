import AppKit
import CoreText

/// Load each face once on demand. The fonts stay in IDEA's runtime and are
/// available only in this process. A machine without IDEA can use installed
/// copies of the same faces, or fall back to the corresponding macOS fonts.
private struct DeskFont {
    static let regular = DeskFont("Inter-Regular.otf", weight: .regular)
    static let heading = DeskFont("Inter-SemiBold.otf", weight: .semibold)
    static let code = DeskFont("JetBrainsMono-Regular.ttf", weight: .regular, mono: true)
    static let strongCode = DeskFont("JetBrainsMono-Bold.ttf", weight: .bold, mono: true)
    private static let directory: URL? = {
        let path = "/Applications/IntelliJ IDEA.app"
        let app =
            FileManager.default.fileExists(atPath: path)
            ? URL(fileURLWithPath: path)
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jetbrains.intellij")
        return app?.appendingPathComponent("Contents/jbr/Contents/Home/lib/fonts")
    }()

    private let common: [NSFont]
    private let build: (CGFloat) -> NSFont
    private init(_ file: String, weight: NSFont.Weight, mono: Bool = false) {
        if let url = Self.directory?.appendingPathComponent(file),
            FileManager.default.isReadableFile(atPath: url.path)
        {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        let name = (file as NSString).deletingPathExtension
        let cjk = weight == .regular ? "PingFangSC-Regular" : "PingFangSC-Semibold"
        func make(_ size: CGFloat) -> NSFont {
            let base =
                NSFont(name: name, size: size)
                ?? (mono
                    ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                    : NSFont.systemFont(ofSize: size, weight: weight))
            guard let chinese = NSFont(name: cjk, size: size) else { return base }
            let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: [chinese.fontDescriptor]])
            return NSFont(descriptor: descriptor, size: size) ?? base
        }
        build = make
        common = (11...15).map { make(CGFloat($0)) }
    }

    func at(_ size: CGFloat) -> NSFont {
        if (11...15).contains(size), size.rounded() == size { return common[Int(size) - 11] }
        return build(size)
    }
}

func face(_ size: CGFloat = 12, _ weight: NSFont.Weight = .regular) -> NSFont {
    (weight.rawValue >= NSFont.Weight.medium.rawValue ? DeskFont.heading : DeskFont.regular).at(max(10,size + CGFloat(DeskType.current.ui - 13)))
}

func codeFace(_ size: CGFloat = 13, _ weight: NSFont.Weight = .regular) -> NSFont {
    (weight.rawValue >= NSFont.Weight.medium.rawValue ? DeskFont.strongCode : DeskFont.code).at(max(10,size + CGFloat(DeskType.current.code - 14)))
}

func workMenu(_ title: String = "") -> NSMenu {
    let menu = NSMenu(title: title)
    menu.font = face(13)
    return menu
}

func styleDialog(_ alert: NSAlert) {
    alert.layout()
    alert.buttons.forEach { $0.font = face(13) }
    alert.suppressionButton?.font = face(12)
    func apply(_ view: NSView) {
        guard view !== alert.accessoryView else { return }
        if let label = view as? NSTextField, !label.isEditable {
            label.font = label.stringValue == alert.messageText ? face(13, .medium) : face(12)
        }
        view.subviews.forEach(apply)
    }
    if let root = alert.window.contentView { apply(root) }
}

struct DeskType: Equatable {
    var ui = 13, code = 14, terminal = 13
    var dark = 0xDBDFE7, light = 0x232936
    static func read(_ defaults: UserDefaults) -> DeskType {
        guard let a = defaults.array(forKey:"KiteDesk.typography") as? [Int], a.count == 5,
              (11...16).contains(a[0]), (10...28).contains(a[1]), (10...26).contains(a[2]),
              (0...0xffffff).contains(a[3]), (0...0xffffff).contains(a[4]) else {return DeskType()}
        return DeskType(ui:a[0],code:a[1],terminal:a[2],dark:a[3],light:a[4])
    }
    func store(_ defaults: UserDefaults) {
        defaults.set([ui,code,terminal,dark,light],forKey:"KiteDesk.typography")
    }
    static var current = read(.standard)
    static func terminalFont(_ bold: Bool) -> NSFont {
        (bold ? DeskFont.strongCode : DeskFont.code).at(CGFloat(current.terminal))
    }
    static func terminalInk(light: Bool) -> Int32 {
        if light { return current.light == 0x232936 ? 0x252B38 : Int32(current.light) }
        return current.dark == 0xDBDFE7 ? 0xC5CAD4 : Int32(current.dark)
    }
}
