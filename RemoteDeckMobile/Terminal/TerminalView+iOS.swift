import UIKit
import GhosttyEngine

/// The terminal tab's view on iOS (Design › Terminal on iOS): draws `GhosttyTerminalSurface`'s row cache
/// as the Mac's `TerminalView` does, and turns touches and keys into terminal input.
/// - Software keyboard: `UIKeyInput` with no autocorrection, capitalization or smart punctuation; the
///   accessory row (`TerminalAccessoryKey`) adds Esc, sticky Ctrl, Tab, arrows and the symbols a phone
///   keyboard hides.
/// - Hardware keyboard: `pressesBegan`/`pressesEnded` through `TerminalUIKeyTranslator`; text keys go back
///   to the system so the layout applies (the view is a `UIKeyInput`, not a `UITextInput`: there is no
///   marked text, so input methods that compose, such as CJK, are not supported yet). A key taken here
///   repeats while held, and its release is always sent, even after its modifier went.
/// - Touch: a tap shows the keyboard; a one-finger drag scrolls (the scrollback, or wheel reports while
///   the program tracks the mouse).
/// - Paste only on an explicit action (⌘V, the accessory row's paste key). The accessory key reads
///   `UIPasteboard` directly, so iOS asks for paste permission each time; ⌘V does not. A `UIPasteControl`
///   (no prompt) comes with the edit menu in T10.4b.
@MainActor
final class TerminalView: UIView, UIKeyInput {
    weak var surface: GhosttyTerminalSurface?

    /// The pasteboard: the general one in the app, replaced in tests.
    var readPasteboard: () -> String? = { UIPasteboard.general.string }
    var writePasteboard: (String) -> Void = { UIPasteboard.general.string = $0 }
    /// Localizes the accessory row's VoiceOver labels (set by the SwiftUI view).
    var localize: (String) -> String = { $0 } {
        didSet { accessoryBar.localize = localize }
    }
    /// The accessory row's Ctrl is armed: the next typed character goes out as its ⌃ chord.
    private(set) var controlArmed = false {
        didSet { accessoryBar.controlArmed = controlArmed }
    }

    var focusOverride: Bool?
    private var scrollRemainder: CGFloat = 0
    /// Hardware keys whose press reached the terminal: only their releases are sent.
    private var keysDown: [Int: VTKey] = [:]
    /// The held named key that repeats (arrows, Delete, F-keys…), and its timer.
    private var repeating: (usage: Int, event: VTKeyEvent)?
    private var repeatTimer: Timer?
    static let repeatDelay: TimeInterval = 0.4
    static let repeatInterval: TimeInterval = 0.05
    private lazy var accessoryBar = TerminalAccessoryBar { [weak self] key in self?.accessoryTapped(key) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = [.allowsDirectInteraction, .updatesFrequently]
        accessibilityLabel = "Terminal"
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: TerminalView, _: UITraitCollection) in
            view.surface?.layoutGrid()
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Interface used by GhosttyTerminalSurface

    var hasTerminalFocus: Bool { focusOverride ?? isFirstResponder }

    /// Pixels per point of the screen the view is on.
    var displayScale: CGFloat {
        let scale = traitCollection.displayScale
        return scale > 0 ? scale : (window?.screen.scale ?? 3)
    }

    func setAccessibilityLabel(_ label: String) { accessibilityLabel = label }

    func themeChanged() {
        if let background = surface?.theme.background.cgColor { backgroundColor = UIColor(cgColor: background) }
        setNeedsDisplay()
    }

    func contentChanged() {}

    override var accessibilityValue: String? {
        get { surface?.visibleText }
        set {}
    }

    /// OSC 52 writes: taken only while the app is in front and this view's window is key.
    func remoteCopy(_ text: String) -> Bool {
        guard window?.isKeyWindow == true, UIApplication.shared.applicationState == .active else { return false }
        writePasteboard(text)
        return true
    }

    // MARK: Layout and drawing

    override func layoutSubviews() {
        super.layoutSubviews()
        surface?.layoutGrid()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        surface?.layoutGrid()
    }

    override func draw(_ rect: CGRect) {
        guard let surface, let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(surface.theme.background.cgColor)
        context.fill(rect)
        let grid = surface.grid
        // UIKit's y goes down, as in the Mac's flipped view: the same text matrix.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (y, row) in surface.rowLayouts.enumerated() {
            let rowRect = grid.rowRect(y, width: bounds.width)
            guard rowRect.intersects(rect) else { continue }
            row.draw(in: context, at: rowRect.minY)
        }
    }

    // MARK: Focus

    override var canBecomeFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        defer { surface?.focusChanged() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { surface?.focusChanged() }
        releaseHeldKeys()
        return super.resignFirstResponder()
    }

    /// Focus gone with keys held: their releases are sent now (no key stays down in the program).
    func releaseHeldKeys() {
        stopRepeat()
        for (_, key) in keysDown { surface?.send([VTKeyEvent(key: key, action: .release)]) }
        keysDown = [:]
    }

    override var inputAccessoryView: UIView? { accessoryBar }

    @objc private func tapped() {
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    // MARK: UIKeyInput / UITextInputTraits

    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .default
    var returnKeyType: UIReturnKeyType = .default
    var inlinePredictionType: UITextInlinePredictionType = .no

    func insertText(_ text: String) {
        guard let surface else { return }
        for character in text {
            switch character {
            case "\n", "\r":
                surface.send([VTKeyEvent(key: .enter)])
            case "\t":
                surface.send([VTKeyEvent(key: .tab)])
            default:
                if controlArmed, let chord = TerminalUIKeyTranslator.controlChord(for: character) {
                    controlArmed = false
                    surface.send([chord])
                } else {
                    surface.sendText(String(character))
                }
            }
        }
        controlArmed = false
    }

    func deleteBackward() {
        surface?.send([VTKeyEvent(key: .backspace)])
    }

    // MARK: Hardware keyboard

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var passed: Set<UIPress> = []
        for press in presses {
            guard let key = press.key, handle(key, isRelease: false) else { passed.insert(press); continue }
        }
        if !passed.isEmpty { super.pressesBegan(passed, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var passed: Set<UIPress> = []
        for press in presses {
            guard let key = press.key, let vtKey = keysDown.removeValue(forKey: key.keyCode.rawValue) else {
                passed.insert(press)
                continue
            }
            // Taken at its press: its release goes to the terminal whatever the modifiers are now.
            if repeating?.usage == key.keyCode.rawValue { stopRepeat() }
            surface?.send([VTKeyEvent(key: vtKey, action: .release,
                                      mods: TerminalUIKeyTranslator.vtMods(Self.modifiers(key.modifierFlags)))])
        }
        if !passed.isEmpty { super.pressesEnded(passed, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var passed: Set<UIPress> = []
        for press in presses {
            guard let key = press.key, let vtKey = keysDown.removeValue(forKey: key.keyCode.rawValue) else {
                passed.insert(press)
                continue
            }
            if repeating?.usage == key.keyCode.rawValue { stopRepeat() }
            surface?.send([VTKeyEvent(key: vtKey, action: .release)])
        }
        if !passed.isEmpty { super.pressesCancelled(passed, with: event) }
    }

    /// `true` when the key was taken here (not passed to the system).
    private func handle(_ key: UIKey, isRelease: Bool) -> Bool {
        guard let surface else { return false }
        let input = TerminalUIKeyInput(hidUsage: key.keyCode.rawValue, modifiers: Self.modifiers(key.modifierFlags),
                                       characters: key.characters,
                                       charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                                       isRelease: isRelease, optionAsMeta: surface.appearance.optionAsMeta)
        switch TerminalUIKeyTranslator.action(for: input) {
        case .system:
            return false
        case .fontSizeStep(let step):
            surface.onFontSizeStep(step)
            return true
        case .send(var event):
            if controlArmed {
                // The accessory row's Ctrl applies to a hardware key too.
                event.mods.insert(.control)
                event.text = ""
                controlArmed = false
            }
            keysDown[input.hidUsage] = event.key
            surface.send([event])
            if TerminalUIKeyTranslator.namedKeyUsages.contains(input.hidUsage) { startRepeat(input.hidUsage, event) }
            return true
        }
    }

    private func startRepeat(_ usage: Int, _ event: VTKeyEvent) {
        stopRepeat()
        var repeated = event
        repeated.action = .repeat
        repeating = (usage, repeated)
        repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginRepeating() }
        }
    }

    private func beginRepeating() {
        repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.repeatTick() }
        }
    }

    /// One repeat of the held key (the timer; tests call it directly).
    func repeatTick() {
        guard let repeating, let surface else { return stopRepeat() }
        surface.send([repeating.event])
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeating = nil
    }

    var isRepeatingKey: Bool { repeating != nil }

    nonisolated static func modifiers(_ flags: UIKeyModifierFlags) -> TerminalUIModifiers {
        var modifiers: TerminalUIModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.alternate) { modifiers.insert(.alternate) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.alphaShift) { modifiers.insert(.alphaShift) }
        return modifiers
    }

    // MARK: Paste

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return surface != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard let surface, let text = readPasteboard(), !text.isEmpty else { return }
        surface.paste(text)
    }

    // MARK: Accessory row

    func accessoryTapped(_ key: TerminalAccessoryKey) {
        guard let surface else { return }
        switch key.effect {
        case .send(let event):
            var event = event
            if controlArmed { event.mods.insert(.control) }
            controlArmed = false
            surface.send([event])
        case .text(let text):
            insertText(text)
        case .toggleControl:
            controlArmed.toggle()
        case .paste:
            paste(nil)
        }
    }

    // MARK: Scrolling

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let surface else { return }
        switch pan.state {
        case .began:
            scrollRemainder = 0
        case .changed:
            scrollRemainder += pan.translation(in: self).y
            pan.setTranslation(.zero, in: self)
            let whole = (scrollRemainder / surface.grid.cellHeight).rounded(.towardZero)
            guard whole != 0 else { return }
            scrollRemainder -= whole * surface.grid.cellHeight
            let point = pan.location(in: self)
            let scale = displayScale
            // A finger dragged down reveals older lines, as a scroll view does.
            surface.scroll(rows: Int(-whole), at: CGPoint(x: point.x * scale, y: point.y * scale),
                           geometry: mouseGeometry, mods: [])
        default:
            break
        }
    }

    private var mouseGeometry: VTMouseGeometry {
        let scale = displayScale
        let grid = surface?.grid ?? TerminalGrid(cellWidth: 8, cellHeight: 16, ascent: 12)
        return VTMouseGeometry(width: bounds.width * scale, height: bounds.height * scale,
                               cellWidth: grid.cellWidth * scale, cellHeight: grid.cellHeight * scale,
                               paddingX: TerminalGrid.padding * scale, paddingY: TerminalGrid.padding * scale)
    }
}

/// The row of keys above the software keyboard.
@MainActor
final class TerminalAccessoryBar: UIInputView {
    private let onTap: (TerminalAccessoryKey) -> Void
    private var buttons: [TerminalAccessoryKey: UIButton] = [:]
    var controlArmed = false {
        didSet { buttons[.control]?.isSelected = controlArmed }
    }
    var localize: (String) -> String = { $0 } {
        didSet { for (key, button) in buttons { button.accessibilityLabel = localize(key.accessibilityKey) } }
    }

    init(onTap: @escaping (TerminalAccessoryKey) -> Void) {
        self.onTap = onTap
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 44), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.distribution = .fillProportionally
        for key in TerminalAccessoryKey.allCases {
            let button = makeButton(key)
            buttons[key] = button
            stack.addArrangedSubview(button)
        }
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            stack.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeButton(_ key: TerminalAccessoryKey) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        if let title = key.title {
            var attributes = AttributeContainer()
            attributes.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .medium)
            configuration.attributedTitle = AttributedString(title, attributes: attributes)
        }
        if let symbol = key.symbol { configuration.image = UIImage(systemName: symbol) }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [onTap] _ in onTap(key) })
        if key == .control {
            button.changesSelectionAsPrimaryAction = false
            button.configurationUpdateHandler = { button in
                var updated = button.configuration
                updated?.baseBackgroundColor = button.isSelected ? .tintColor : nil
                updated?.baseForegroundColor = button.isSelected ? .white : nil
                button.configuration = updated
            }
        }
        button.accessibilityLabel = key.accessibilityKey
        // Taps here must not take the keyboard from the terminal.
        button.isExclusiveTouch = true
        return button
    }
}
