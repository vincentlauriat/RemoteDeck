import Foundation
import GhosttyEngine

/// The modifiers of a hardware key press on iOS (`UIKeyModifierFlags`), as a plain value so the
/// translation is tested without a keyboard.
struct TerminalUIModifiers: OptionSet, Equatable, Sendable {
    let rawValue: Int
    static let shift = TerminalUIModifiers(rawValue: 1 << 0)
    static let control = TerminalUIModifiers(rawValue: 1 << 1)
    static let alternate = TerminalUIModifiers(rawValue: 1 << 2)
    static let command = TerminalUIModifiers(rawValue: 1 << 3)
    static let alphaShift = TerminalUIModifiers(rawValue: 1 << 4)
}

/// One hardware key press or release (`UIPress.key`).
struct TerminalUIKeyInput: Equatable {
    /// `UIKey.keyCode` (USB HID usage page 7).
    var hidUsage: Int
    var modifiers: TerminalUIModifiers = []
    /// `UIKey.characters`: what the layout typed with the modifiers held.
    var characters: String = ""
    /// `UIKey.charactersIgnoringModifiers`: the layout's character with no modifier (AZERTY's
    /// physical Q: "a").
    var charactersIgnoringModifiers: String = ""
    var isRelease = false
    /// Settings › "Use ⌥ as Meta".
    var optionAsMeta = false
}

/// What the terminal view does with a hardware key (AppFlow › Terminal tab › Type, iOS).
enum TerminalUIKeyAction {
    /// The system keeps it: ⌘ chords (paste, the app's commands), plain text keys, which come back
    /// through `UIKeyInput.insertText` with the layout applied, and Return, Tab and Backspace with no
    /// modifier, which come back through `insertText` / `deleteBackward` with the system's key repeat.
    case system
    /// ⌘+ / ⌘− (and ⌘=): the font size.
    case fontSizeStep(Int)
    /// Sent to libghostty-vt's key encoder.
    case send(VTKeyEvent)
}

/// The iOS counterpart of `TerminalKeyTranslator` (macOS). Text goes through the system so the
/// keyboard layout, dead keys and input methods apply; the encoder gets what produces no text: ⌃
/// chords, ⌥ chords when ⌥ is Meta, and named keys (arrows, Esc, Tab, Return, Delete, F-keys…).
enum TerminalUIKeyTranslator {
    /// HID usages of keys that type no text of their own.
    static let namedKeyUsages: Set<Int> = {
        var usages: Set<Int> = [0x28, 0x29, 0x2A, 0x2B, 0x58]   // Return, Esc, Backspace, Tab, keypad Enter
        usages.formUnion(0x3A...0x45)                            // F1…F12
        usages.formUnion(0x68...0x73)                            // F13…F24
        usages.formUnion(0x49...0x52)                            // Insert, Home, PgUp, Delete, End, PgDn, arrows
        return usages
    }()

    static func action(for input: TerminalUIKeyInput) -> TerminalUIKeyAction {
        let held = input.modifiers
        if held.contains(.command), !held.contains(.control), !held.contains(.alternate) {
            guard !input.isRelease else { return .system }
            switch input.charactersIgnoringModifiers {
            case "+", "=": return .fontSizeStep(1)
            case "-": return .fontSizeStep(-1)
            default: return .system
            }
        }
        let isNamed = namedKeyUsages.contains(input.hidUsage)
        let isControl = held.contains(.control)
        let isMeta = held.contains(.alternate) && input.optionAsMeta
        guard isNamed || isControl || isMeta else { return .system }
        if systemRepeatedUsages.contains(input.hidUsage), held.isDisjoint(with: [.shift, .control, .alternate]) {
            return .system
        }
        let unshiftedForMeta = TerminalText.sanitized(input.charactersIgnoringModifiers)
        if isMeta, !isControl, !isNamed, held.contains(.shift),
           !unshiftedForMeta.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) {
            // ⌥⇧ on a digit or symbol: its shifted character is not known here (the Mac reads it from
            // the layout); the system composes it instead.
            return .system
        }

        let mods = vtMods(held)
        let unshiftedText = TerminalText.sanitized(input.charactersIgnoringModifiers)
        let unshifted = isNamed ? nil : unshiftedText.unicodeScalars.first
        let key = VTKey.logical(physical: VTKey.fromHIDUsage(input.hidUsage), unshifted: unshifted)
        let action: VTKeyEvent.Action = input.isRelease ? .release : .press
        var text = ""
        if isMeta, !isControl, !isNamed, !input.isRelease {
            // ⌥ as Meta: the key's own character (⇧ applied), the encoder adds the Esc prefix.
            text = held.contains(.shift) ? unshiftedText.uppercased() : unshiftedText
        }
        return .send(VTKeyEvent(key: key, action: action, mods: mods,
                                consumedMods: text.isEmpty ? [] : mods.intersection([.shift]),
                                text: text, unshifted: unshifted))
    }

    /// Return, Tab and Backspace (HID): left to the system when no modifier is held, so they repeat.
    static let systemRepeatedUsages: Set<Int> = [0x28, 0x2A, 0x2B]

    /// A character typed through the software keyboard while the accessory row's Ctrl is armed: the
    /// ⌃ chord of that character's key, or nil when the character has no key of its own (é, emoji),
    /// which is then typed as is. "_", "@" and "^" are ⌃/, ⌃2 and ⌃6, as in xterm (^_, ^@, ^^).
    static func controlChord(for character: Character) -> VTKeyEvent? {
        if let (usage, scalar) = shiftedControlKeys[character] {
            return VTKeyEvent(key: .fromHIDUsage(usage), mods: .control, unshifted: scalar)
        }
        guard let scalar = String(character).lowercased().unicodeScalars.first, scalar.isASCII else { return nil }
        let key = VTKey.logical(physical: .unidentified, unshifted: scalar)
        guard key != .unidentified else { return nil }
        return VTKeyEvent(key: key, mods: .control, unshifted: scalar)
    }

    private static let shiftedControlKeys: [Character: (Int, Unicode.Scalar)] = [
        "_": (0x38, "/"), "@": (0x1F, "2"), "^": (0x23, "6"),
    ]

    static func vtMods(_ modifiers: TerminalUIModifiers) -> VTMods {
        var mods: VTMods = []
        if modifiers.contains(.shift) { mods.insert(.shift) }
        if modifiers.contains(.control) { mods.insert(.control) }
        if modifiers.contains(.alternate) { mods.insert(.alt) }
        if modifiers.contains(.command) { mods.insert(.command) }
        if modifiers.contains(.alphaShift) { mods.insert(.capsLock) }
        return mods
    }
}
