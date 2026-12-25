import AppKit

/// A nil application appearance leaves AppKit in charge, including automatic
/// daytime and nighttime changes. This preference never changes macOS itself.
enum DeskTheme: String, CaseIterable {
    case dark, light, system
    var title: String {
        switch self {
        case .dark: return "黑色"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }
    var appearance: NSAppearance? {
        switch self {
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }
    static let key = "KiteDesk.appearance"
    static private(set) var current: Self = .system
    private static var observation: NSKeyValueObservation?
    private static let windows = NSHashTable<NSWindow>.weakObjects()

    static func track(_ window: NSWindow) {
        windows.add(window)
    }

    private static func refresh(_ app: NSApplication) {
        // AppKit can defer updating a hidden or minimized window. Refresh the
        // inherited appearance immediately and leave system following intact.
        for window in windows.allObjects where window.appearance == nil
            && dark(window.effectiveAppearance) != dark(app.effectiveAppearance) {
            window.appearance = app.effectiveAppearance
            window.appearance = nil
        }
        ThemeLayers.updateAll()
    }

    static func install(_ app: NSApplication, defaults: UserDefaults = .standard) {
        observation = app.observe(\.effectiveAppearance, options: [.new]) { application, _ in
            DispatchQueue.main.async { refresh(application) }
        }
        let saved = defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system
        saved.apply(to: app, saveTo: nil)
    }

    func apply(to app: NSApplication, saveTo defaults: UserDefaults?) {
        Self.current = self
        defaults?.set(rawValue, forKey: Self.key)
        app.appearance = appearance
        Self.refresh(app)
    }

    static func dark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func color(_ darkValue: Int, _ lightValue: Int) -> NSColor {
        func fixed(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                    blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        let black = fixed(darkValue), white = fixed(lightValue)
        return NSColor(name: nil) { dark($0) ? black : white }
    }
}

/// A layer holds a fixed CGColor. Keep its original NSColor so the same views
/// can be recolored without rebuilding their state or replacing an active field.
private final class ThemeLayers {
    private static let layers = NSMapTable<NSView, ThemeLayers>.weakToStrongObjects()
    var fill: NSColor?
    var border: NSColor?

    static func palette(for view: NSView) -> ThemeLayers {
        if let entry = layers.object(forKey: view) { return entry }
        let entry = ThemeLayers()
        layers.setObject(entry, forKey: view)
        return entry
    }

    func update(_ view: NSView) {
        let appearance = view.window == nil ? NSApp.effectiveAppearance : view.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            if let fill { view.layer?.backgroundColor = fill.cgColor }
            if let border { view.layer?.borderColor = border.cgColor }
        }
    }

    static func updateAll() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for case let view as NSView in layers.keyEnumerator().allObjects {
            layers.object(forKey: view)?.update(view)
            view.needsDisplay = true
        }
        CATransaction.commit()
    }
}

extension NSView {
    func kdBackground(_ color: NSColor) {
        let palette = ThemeLayers.palette(for: self)
        palette.fill = color
        palette.update(self)
    }
    func kdBorder(_ color: NSColor) {
        let palette = ThemeLayers.palette(for: self)
        palette.border = color
        palette.update(self)
    }
    func kdUpdateColors() {
        ThemeLayers.palette(for: self).update(self)
        needsDisplay = true
    }
}
