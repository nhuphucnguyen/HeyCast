import AppKit
import SwiftUI

/// True when the OS ships the Liquid Glass APIs (macOS 26+); evaluated once
/// so callers can branch without sprinkling #available everywhere.
let liquidGlassSupported: Bool = {
    if #available(macOS 26.0, *) { return true }
    return false
}()

/// Colors and fonts derived from the user's theme config.
///
/// Colors are semantic, appearance-aware system colors (labelColor,
/// separatorColor, …) that resolve against the window's effective appearance
/// and pick up Increase Contrast automatically. The theme mode itself is
/// applied app-wide through `NSApp.appearance` (see `ThemeMode.appearance`),
/// so the launcher panel and Settings always agree. Custom hex colors from the
/// config override the semantic defaults.
struct Theme {
    var textColor: Color
    var secondaryText: Color
    /// Decorative glyphs and inactive affordances only — too faint for text.
    var tertiaryText: Color
    var placeholderText: Color
    var separator: Color
    /// Inset surfaces on the panel: search field, input boxes, cards.
    var fill: Color
    var hoverRow: Color
    var focusedRow: Color
    /// The user's own chat bubbles.
    var accentFill: Color
    /// Scrim drawn over the glass/vibrancy material so text keeps its
    /// contrast whatever is behind the panel.
    var backgroundColor: Color
    var blur: Bool
    /// Liquid Glass panel background requested by config — only effective
    /// when `usesGlass` says the OS supports it.
    var liquidGlass: Bool = false
    var showIcons: Bool
    var showScrollBar: Bool
    var fontName: String?
    var isDark: Bool
    /// The user's custom background hex, if any — tints the Liquid Glass
    /// material instead of replacing it.
    var customBackgroundHex: String?

    /// Glass is actually rendered: configured on AND the OS has the API.
    var usesGlass: Bool { liquidGlass && liquidGlassSupported }

    static let standard = Theme(
        textColor: Color(nsColor: .labelColor),
        // secondaryLabelColor (50%) and placeholderTextColor (25%) fall
        // below 4.5:1 on the translucent panel; these keep the same
        // label-color hierarchy at alphas that hold 4.5:1 (3:1 for the
        // tertiary glyphs) over the scrim.
        secondaryText: Color(nsColor: .adaptive(light: .labelColor, 0.64, dark: .labelColor, 0.66, contrastBoost: 0.15)),
        tertiaryText: Color(nsColor: .adaptive(light: .labelColor, 0.45, dark: .labelColor, 0.46, contrastBoost: 0.2)),
        placeholderText: Color(nsColor: .adaptive(light: .labelColor, 0.6, dark: .labelColor, 0.66, contrastBoost: 0.15)),
        separator: Color(nsColor: .separatorColor),
        fill: Color(nsColor: .adaptive(light: .black, 0.05, dark: .white, 0.07, contrastBoost: 0.08)),
        hoverRow: Color(nsColor: .adaptive(light: .black, 0.05, dark: .white, 0.07, contrastBoost: 0.06)),
        focusedRow: Color(nsColor: .adaptive(light: .black, 0.13, dark: .white, 0.18, contrastBoost: 0.10)),
        accentFill: Color(nsColor: .adaptive(light: .controlAccentColor, 0.16, dark: .controlAccentColor, 0.32, contrastBoost: 0.1)),
        backgroundColor: .clear,
        blur: true, showIcons: true, showScrollBar: false, fontName: nil, isDark: false
    )

    static func resolve(config: Config, systemDark: Bool) -> Theme {
        var base = Theme.standard
        switch config.theme.mode {
        case .dark: base.isDark = true
        case .light: base.isDark = false
        case .system: base.isDark = systemDark
        }
        base.blur = config.theme.blur
        base.liquidGlass = config.theme.liquidGlass
        base.showIcons = config.theme.showIcons
        base.showScrollBar = config.theme.showScrollBar
        base.fontName = config.theme.fontName
        // Glass and vibrancy both let the desktop through; a window-background
        // scrim keeps the panel from going washed-out grey (dark glass over
        // a light desktop) and holds text contrast.
        base.backgroundColor = scrim(glass: base.usesGlass)
        if let hex = config.theme.backgroundColor, let nsColor = NSColor(hex: hex) {
            base.customBackgroundHex = hex
            base.backgroundColor = Color(nsColor: nsColor.withAlphaComponent(0.94))
            base.fill = nsColor.lighten(0.12).swiftColor.alpha(0.7)
            base.focusedRow = nsColor.lighten(0.22).swiftColor.alpha(0.9)
            base.hoverRow = nsColor.lighten(0.10).swiftColor.alpha(0.6)
        }
        if let hex = config.theme.textColor, let nsColor = NSColor(hex: hex) {
            base.textColor = Color(nsColor: nsColor)
            base.secondaryText = Color(nsColor: nsColor.withAlphaComponent(0.7))
            base.placeholderText = Color(nsColor: nsColor.withAlphaComponent(0.6))
            base.tertiaryText = Color(nsColor: nsColor.withAlphaComponent(0.4))
            base.separator = Color(nsColor: nsColor.withAlphaComponent(0.18))
        }
        return base
    }

    static func scrim(glass: Bool) -> Color {
        Color(nsColor: glass
            ? .adaptive(light: .windowBackgroundColor, 0.35, dark: .windowBackgroundColor, 0.86, contrastBoost: 0.12)
            : .adaptive(light: .windowBackgroundColor, 0.75, dark: .windowBackgroundColor, 0.75, contrastBoost: 0.2))
    }

    /// The fixed appearance matching `isDark`, for resolving dynamic colors
    /// outside a view hierarchy (e.g. CSS for web content).
    var nsAppearance: NSAppearance {
        NSAppearance(named: isDark ? .darkAqua : .aqua)!
    }

    /// Resolves a (possibly dynamic) color to concrete components for this
    /// theme's appearance.
    func resolved(_ color: Color) -> NSColor {
        var result = NSColor(color)
        nsAppearance.performAsCurrentDrawingAppearance {
            result = (NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color))
        }
        return result
    }

    func uiFont(size: CGFloat) -> NSFont {
        if let name = fontName, let font = NSFont(name: name, size: size) {
            return font
        }
        return NSFont.systemFont(ofSize: size)
    }
}

extension Color {
    init(srgbRed r: CGFloat, green g: CGFloat, blue b: CGFloat, alpha a: CGFloat) {
        self.init(NSColor(srgbRed: r, green: g, blue: b, alpha: a))
    }

    func alpha(_ value: CGFloat) -> Color {
        Color(nsColor: NSColor(self).withAlphaComponent(value))
    }
}

extension ThemeMode {
    /// What NSApp.appearance should be: nil lets every window follow macOS.
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

extension NSColor {
    /// A dynamic color from a light and a dark base with alphas; under
    /// Increase Contrast the alpha grows by `contrastBoost`.
    static func adaptive(light: NSColor, _ lightAlpha: CGFloat, dark: NSColor, _ darkAlpha: CGFloat,
                         contrastBoost: CGFloat = 0) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua,
                                                    .accessibilityHighContrastAqua,
                                                    .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let highContrast = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            var base = isDark ? dark : light
            // Bases may be dynamic themselves (windowBackgroundColor):
            // resolve them for the appearance being asked about.
            appearance.performAsCurrentDrawingAppearance {
                base = base.usingColorSpace(.sRGB) ?? base
            }
            let alpha = (isDark ? darkAlpha : lightAlpha) + (highContrast ? contrastBoost : 0)
            return base.withAlphaComponent(min(1, alpha))
        }
    }

    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if s.count == 8 {
            r = CGFloat((v >> 24) & 0xFF) / 255
            g = CGFloat((v >> 16) & 0xFF) / 255
            b = CGFloat((v >> 8) & 0xFF) / 255
            a = CGFloat(v & 0xFF) / 255
        } else {
            r = CGFloat((v >> 16) & 0xFF) / 255
            g = CGFloat((v >> 8) & 0xFF) / 255
            b = CGFloat(v & 0xFF) / 255
            a = 1
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    func lighten(_ amount: CGFloat) -> NSColor {
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        usingColorSpace(.sRGB)?.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        return NSColor(hue: hue, saturation: sat, brightness: min(1, bri + amount), alpha: alpha)
    }

    var swiftColor: Color { Color(nsColor: self) }
}
