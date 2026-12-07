import Foundation

/// Text the terminal's key encoder may receive (macOS and iOS).
enum TerminalText {
    /// Text that is not a control character nor in the Mac's function-key range (U+F700…U+F8FF), which
    /// the encoder must not receive.
    static func sanitized(_ text: String) -> String {
        text.unicodeScalars.allSatisfy(isText) ? text : ""
    }

    static func isText(_ scalar: Unicode.Scalar) -> Bool {
        !(scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value))
    }
}
