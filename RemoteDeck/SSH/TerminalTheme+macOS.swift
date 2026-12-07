import AppKit
import SwiftUI
import CoreText
import GhosttyEngine

extension VTColor {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    /// An `NSColor` (a colour panel's) in sRGB, rounded to 8 bits per channel; `nil` if it has no RGB form.
    init?(nsColor: NSColor) {
        guard let rgb = nsColor.usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
        self.init(r: channel(rgb.redComponent), g: channel(rgb.greenComponent), b: channel(rgb.blueComponent))
    }

    /// The colour a SwiftUI `ColorPicker` shows (Settings › Terminal).
    var color: Color { Color(nsColor: nsColor) }

    /// A SwiftUI `ColorPicker`'s colour, through `init?(nsColor:)`.
    init?(color: Color) { self.init(nsColor: NSColor(color)) }
}

/// The macOS side of `TerminalFonts` (T10.2): installed families through `NSFontManager`.
extension TerminalFonts {
    /// The system's monospaced face (SF Mono), the fallback when the bundled font is missing.
    static func systemMonospaced(size: CGFloat, bold: Bool) -> CTFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular) as CTFont
    }

    /// The four faces of an installed family (a missing bold or italic face reuses the closest one).
    static func installed(family: String, size: CGFloat) -> (CTFont, CTFont, CTFont, CTFont)? {
        let manager = NSFontManager.shared
        guard let regular = manager.font(withFamily: family, traits: [], weight: 5, size: size)
                ?? manager.font(withFamily: family, traits: [.unboldFontMask], weight: 5, size: size) else { return nil }
        let bold = manager.font(withFamily: family, traits: .boldFontMask, weight: 9, size: size) ?? regular
        let italic = manager.font(withFamily: family, traits: .italicFontMask, weight: 5, size: size) ?? regular
        let boldItalic = manager.font(withFamily: family, traits: [.boldFontMask, .italicFontMask], weight: 9, size: size)
            ?? bold
        return (regular as CTFont, bold as CTFont, italic as CTFont, boldItalic as CTFont)
    }

    /// The installed fixed-pitch families, sorted, JetBrains Mono (bundled, listed apart) excluded.
    static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") && $0 != familyName }
        return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
