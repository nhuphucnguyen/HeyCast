import AppKit
import SwiftUI

/// Colors of the capture overlay: warm paper surfaces, ink controls. Fixed, not
/// themed, because the overlay sits on arbitrary screen content.
enum Theme {
    // Surfaces
    static let paper = Color(hex: 0xFAF6EC)
    static let keycapFill = Color(hex: 0xF0EADC)
    static let keycapBorder = Color(hex: 0xE2DACA)

    // Ink
    static let ink = Color(hex: 0x1C1B17)
    static let inkOnInk = Color(hex: 0xFAF6EC)
    static let inkNSColor = NSColor(hex: 0x1C1B17)
    static let keycapLabel = Color(hex: 0x4A453B)

    // Overlay / toolbar
    static let strokeInactive = Color(hex: 0xC4BBA6)
    static let toolGlyph = Color(hex: 0x3A362D)
    static let quietGlyph = Color(hex: 0x5A5445)

    static let markerColors: [NSColor] = [
        Theme.inkNSColor,
        NSColor(hex: 0xE5484D), // red
        NSColor(hex: 0xF5A623), // amber
        NSColor(hex: 0x4E9A51)  // green
    ]
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// A single keyboard keycap, e.g. the "⌘" in a "⌘⇧2" hint.
struct Keycap: View {
    let symbol: String
    /// `true` when the keycap sits on an ink-filled surface (inverted styling).
    var inverted = false

    var body: some View {
        Text(symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(inverted ? Theme.inkOnInk : Theme.keycapLabel)
            .frame(minWidth: 22, minHeight: 22)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(inverted ? Color.white.opacity(0.18) : Theme.keycapFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(inverted ? .clear : Theme.keycapBorder, lineWidth: inverted ? 0 : 1)
            )
    }
}
