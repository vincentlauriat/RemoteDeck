import SwiftUI
import UIKit
import GhosttyEngine

/// The iOS side of the terminal colour seam (`TerminalTheme+macOS.swift`).
extension VTColor {
    var uiColor: UIColor {
        UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    /// The colour a SwiftUI `ColorPicker` shows (Settings › Terminal).
    var color: Color { Color(uiColor: uiColor) }

    /// A `UIColor` in sRGB, rounded to 8 bits per channel; `nil` if it has no RGB form.
    init?(uiColor: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func channel(_ value: CGFloat) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
        self.init(r: channel(red), g: channel(green), b: channel(blue))
    }

    /// A SwiftUI `ColorPicker`'s colour, through `init?(uiColor:)`.
    init?(color: Color) { self.init(uiColor: UIColor(color)) }
}
