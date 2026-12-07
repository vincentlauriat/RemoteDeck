import CoreGraphics
import Foundation
import GhosttyEngine

/// How the terminal looks: the colours (`AppSettings.terminalTheme(isDark:)`: the theme chosen in
/// Settings › Terminal, the automatic one following the window's light or dark appearance), the font
/// family and size (`AppSettings.terminalFontSize`, ⌘+ / ⌘−) and ⌥ as Meta (Settings › Terminal).
struct TerminalAppearance: Equatable {
    var theme: TerminalTheme
    /// `nil`: the bundled JetBrains Mono.
    var fontFamily: String?
    var fontSize: CGFloat
    var optionAsMeta: Bool

    init(theme: TerminalTheme, fontFamily: String? = nil, fontSize: CGFloat, optionAsMeta: Bool) {
        self.theme = theme
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.optionAsMeta = optionAsMeta
    }

    /// The automatic theme for a light or dark window, with the bundled font.
    init(isDark: Bool, fontSize: CGFloat, optionAsMeta: Bool) {
        self.init(theme: .forAppearance(isDark: isDark), fontSize: fontSize, optionAsMeta: optionAsMeta)
    }
}

/// The terminal engine behind a terminal tab, as `TerminalSessionModel` sees it (TRD › Architecture ›
/// SSH › Terminal engine). It hides the engine, so the model is tested on `FakeTerminalSurface`; the
/// engine adapter comes with the terminal view (plan Task 9b).
///
/// Contract for an adapter:
/// - `onInput` gets the bytes to send for each key, paste or mouse report, in order.
/// - `onResize` gets the grid size whenever it changes, and once as soon as it is set (attach): the
///   model opens the shell with the last size reported (80 x 24 until then) and sends every later
///   change to the server.
/// - `feed` is called on the main actor at most once per display frame, with every byte received
///   since (`TerminalOutputCoalescer`).
/// - `showSeparator` draws a full-width line with the text, where the previous shell ended, after a
///   reconnect.
@MainActor
protocol TerminalSurface: AnyObject {
    var view: PlatformView { get }
    var onInput: (Data) -> Void { get set }
    var onResize: (_ columns: Int, _ rows: Int) -> Void { get set }
    func feed(_ data: Data)
    func showSeparator(_ text: String)
    func apply(_ appearance: TerminalAppearance)

    // Terminal assistant
    /// OSC 133 `D` from the remote shell (its exit code when given).
    var onCommandEnd: (Int?) -> Void { get set }
    /// Bytes fed and not parsed yet: a snapshot taken now would miss them.
    var pendingBytes: Int { get }
    /// The tab as text (`TerminalSnapshot`).
    func snapshot() -> TerminalSnapshot?
    /// The selected text, nil when nothing is selected.
    var selectionText: String? { get }
    /// The bytes of a named key for the terminal's current modes.
    func encode(_ key: TerminalNamedKey) -> Data
}

/// The context menu's item titles.
struct TerminalMenuTitles {
    var copy = "Copy"
    var paste = "Paste"
    var askAssistant = "Ask Assistant About Selection"
}
