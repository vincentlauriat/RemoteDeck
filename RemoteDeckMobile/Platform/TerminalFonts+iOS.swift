import CoreText
import GhosttyEngine
import UIKit

/// The iOS side of `TerminalFonts` (T10.2): installed families through UIKit and CoreText.
extension TerminalFonts {
    /// The system's monospaced face (SF Mono), the fallback when the bundled font is missing.
    static func systemMonospaced(size: CGFloat, bold: Bool) -> CTFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular) as CTFont
    }

    /// The four faces of an installed family (a missing bold or italic face reuses the closest one).
    /// Regular is asked by weight, as macOS asks `NSFontManager` for weight 5; a bold or italic face
    /// is kept only if it belongs to the family and really carries the trait (UIKit may otherwise
    /// substitute another family or a regular face).
    static func installed(family: String, size: CGFloat) -> (CTFont, CTFont, CTFont, CTFont)? {
        guard UIFont.familyNames.contains(family) else { return nil }
        let base = UIFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.regular],
        ])
        let regular = UIFont(descriptor: base, size: size) as CTFont
        guard CTFontCopyFamilyName(regular) as String == family else { return nil }
        func face(_ traits: CTFontSymbolicTraits) -> CTFont? {
            guard let font = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, traits, traits),
                  CTFontCopyFamilyName(font) as String == family,
                  CTFontGetSymbolicTraits(font).contains(traits) else { return nil }
            return font
        }
        let bold = face(.traitBold) ?? regular
        let italic = face(.traitItalic) ?? regular
        let boldItalic = face([.traitBold, .traitItalic]) ?? bold
        return (regular, bold, italic, boldItalic)
    }

    /// The installed fixed-pitch families, sorted, JetBrains Mono (bundled, listed apart) excluded. A
    /// face counts as fixed-pitch when CoreText marks it monospaced or its "i" and "M" advance alike.
    static func monospacedFamilies() -> [String] {
        UIFont.familyNames
            .filter { family in
                UIFont.fontNames(forFamilyName: family).contains { isFixedPitch(CTFontCreateWithName($0 as CFString, 12, nil)) }
            }
            .filter { !$0.hasPrefix(".") && $0 != familyName }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func isFixedPitch(_ font: CTFont) -> Bool {
        if CTFontGetSymbolicTraits(font).contains(.traitMonoSpace) { return true }
        var characters: [UniChar] = Array("iM".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: 2)
        guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, 2), !glyphs.contains(0) else { return false }
        var advances = [CGSize](repeating: .zero, count: 2)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, 2)
        return abs(advances[0].width - advances[1].width) < 0.01
    }
}
