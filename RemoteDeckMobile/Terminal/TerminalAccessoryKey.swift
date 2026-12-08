import GhosttyEngine

/// The keys above the software keyboard (Design › Terminal on iOS): what a phone keyboard lacks for a
/// shell. Ctrl is sticky: armed, the next typed character is sent as its ⌃ chord, then it disarms.
enum TerminalAccessoryKey: CaseIterable, Hashable {
    case escape, control, tab, left, down, up, right, pipe, tilde, slash, dash, paste

    /// What a tap does.
    enum Effect {
        case send(VTKeyEvent)
        case text(String)
        case toggleControl
        /// A `UIPasteControl` (the system pastes into the view, without a permission prompt).
        case paste
    }

    var effect: Effect {
        switch self {
        case .escape: .send(VTKeyEvent(key: .escape))
        case .tab: .send(VTKeyEvent(key: .tab))
        case .left: .send(VTKeyEvent(key: .arrowLeft))
        case .down: .send(VTKeyEvent(key: .arrowDown))
        case .up: .send(VTKeyEvent(key: .arrowUp))
        case .right: .send(VTKeyEvent(key: .arrowRight))
        case .pipe: .text("|")
        case .tilde: .text("~")
        case .slash: .text("/")
        case .dash: .text("-")
        case .control: .toggleControl
        case .paste: .paste
        }
    }

    /// The button's title: a word for the modifier keys, an SF Symbol name otherwise (`symbol`).
    var title: String? {
        switch self {
        case .escape: "esc"
        case .control: "ctrl"
        case .tab: "tab"
        case .pipe: "|"
        case .tilde: "~"
        case .slash: "/"
        case .dash: "-"
        case .left, .down, .up, .right, .paste: nil
        }
    }

    var symbol: String? {
        switch self {
        case .left: "arrow.left"
        case .down: "arrow.down"
        case .up: "arrow.up"
        case .right: "arrow.right"
        case .paste: "doc.on.clipboard"
        default: nil
        }
    }

    /// Localization key of the VoiceOver label.
    var accessibilityKey: String {
        switch self {
        case .escape: "terminal_key_escape"
        case .control: "terminal_key_control"
        case .tab: "terminal_key_tab"
        case .left: "terminal_key_left"
        case .down: "terminal_key_down"
        case .up: "terminal_key_up"
        case .right: "terminal_key_right"
        case .pipe: "terminal_key_pipe"
        case .tilde: "terminal_key_tilde"
        case .slash: "terminal_key_slash"
        case .dash: "terminal_key_dash"
        case .paste: "menu_paste"
        }
    }
}
