import UIKit
import UniformTypeIdentifiers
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
/// - Touch: a tap shows the keyboard (or clears a selection); a one-finger drag scrolls (the scrollback,
///   or wheel reports while the program tracks the mouse); a long press selects the word under the finger,
///   dragging on extends the selection, and lifting the finger shows the edit menu (Copy, and Paste when
///   the keyboard is up).
/// - Paste only on an explicit action: ⌘V, the edit menu's Paste, or the accessory row's `UIPasteControl`.
///   None of them triggers iOS's paste permission prompt: the view never reads `UIPasteboard` on its own.
@MainActor
final class TerminalView: UIView, UIKeyInput, @MainActor UIEditMenuInteractionDelegate {
    weak var surface: GhosttyTerminalSurface?

    /// The pasteboard: the general one in the app, replaced in tests. Read only on ⌘V or the edit menu's
    /// Paste (system actions: no permission prompt).
    var readPasteboard: () -> String? = { UIPasteboard.general.string }
    var writePasteboard: (String) -> Void = { UIPasteboard.general.string = $0 }
    /// The cell a long press started the selection on.
    private var selectionAnchor: VTPoint?
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    /// Localizes the accessory row's VoiceOver labels (set by the SwiftUI view).
    var localize: (String) -> String = { $0 } {
        didSet {
            accessoryBar.localize = localize
            inlineAccessoryBar.localize = localize
        }
    }
    /// The accessory row's Ctrl is armed: the next typed character goes out as its ⌃ chord.
    private(set) var controlArmed = false {
        didSet {
            accessoryBar.controlArmed = controlArmed
            inlineAccessoryBar.controlArmed = controlArmed
        }
    }
    /// Tabletop posture (iPhone Duo half open): iOS would lift the keyboard's accessory into the fold, so the
    /// keyboard gets none and the layout draws `inlineAccessoryBar` on the keys instead.
    var usesInlineAccessory = false {
        didSet {
            guard usesInlineAccessory != oldValue else { return }
            if isFirstResponder { reloadInputViews() }
        }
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
    private lazy var accessoryBar = makeAccessoryBar()
    /// The same key row, for the layout to place (`usesInlineAccessory`).
    private(set) lazy var inlineAccessoryBar = makeAccessoryBar()

    private func makeAccessoryBar() -> TerminalAccessoryBar {
        let bar = TerminalAccessoryBar { [weak self] key in self?.accessoryTapped(key) }
        bar.pasteTarget = self
        bar.localize = localize
        bar.controlArmed = controlArmed
        return bar
    }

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
        pan.allowedScrollTypesMask = .all   // a trackpad's two fingers or a mouse wheel scroll too
        addGestureRecognizer(pan)
        // A finger that moves before the press is long scrolls instead (the pan wins).
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:))))
        addInteraction(editMenu)
        // The accessory row's `UIPasteControl` pastes plain text into this view.
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.plainText.identifier])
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

    override var inputAccessoryView: UIView? { usesInlineAccessory ? nil : accessoryBar }

    @objc private func tapped() {
        if hasSelectedText {
            surface?.clearSelection()
            editMenu.dismissMenu()
            return
        }
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    // MARK: Selection

    @objc private func longPressed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        switch press.state {
        case .began: beginSelection(at: point)
        case .changed: extendSelection(to: point)
        case .ended: showEditMenu(at: point)
        default: selectionAnchor = nil
        }
    }

    private func cell(at point: CGPoint) -> VTPoint? {
        guard let surface else { return nil }
        return surface.grid.cell(at: point, columns: surface.terminal.columns, rows: surface.terminal.rows)
    }

    /// A long press: the word under the finger.
    func beginSelection(at point: CGPoint) {
        guard let cell = cell(at: point) else { return }
        editMenu.dismissMenu()
        selectionAnchor = cell
        surface?.selectWord(at: cell)
    }

    /// The finger moves on after the long press: from where it started to where it is.
    func extendSelection(to point: CGPoint) {
        guard let anchor = selectionAnchor, let cell = cell(at: point) else { return }
        // Back on the starting cell: the word again, not a one-cell range.
        if cell == anchor { surface?.selectWord(at: anchor) } else { surface?.select(from: anchor, to: cell) }
    }

    private func showEditMenu(at point: CGPoint) {
        selectionAnchor = nil
        guard hasSelectedText else { return }
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    var hasSelectedText: Bool { !(surface?.selectionText ?? "").isEmpty }

    /// Copy: the selection to the pasteboard, then the selection goes.
    func copySelection() {
        guard let text = surface?.selectionText, !text.isEmpty else { return }
        writePasteboard(text)
        surface?.clearSelection()
    }

    override func copy(_ sender: Any?) { copySelection() }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        // Copy is ours (the view need not be first responder); Paste comes from the suggested actions,
        // which the system offers only while the keyboard is up.
        let copy = UIAction(title: localize("menu_copy"), image: UIImage(systemName: "doc.on.doc")) {
            [weak self] _ in self?.copySelection()
        }
        return UIMenu(children: [copy] + Self.removingCopy(suggestedActions))
    }

    /// The suggested actions without the system Copy (ours replaces it), looking inside inline menus.
    static func removingCopy(_ elements: [UIMenuElement]) -> [UIMenuElement] {
        elements.compactMap { element in
            if let command = element as? UICommand, command.action == #selector(UIResponderStandardEditActions.copy(_:)) {
                return nil
            }
            if let menu = element as? UIMenu {
                let children = removingCopy(menu.children)
                return children.isEmpty ? nil : menu.replacingChildren(children)
            }
            return element
        }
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
        if action == #selector(copy(_:)) { return hasSelectedText }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard let surface, let text = readPasteboard(), !text.isEmpty else { return }
        surface.paste(text)
    }

    /// The accessory row's `UIPasteControl`: the system hands the items over, no prompt.
    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            guard let text = object as? String, !text.isEmpty else { return }
            Task { @MainActor in self?.surface?.paste(text) }
        }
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
            break   // a `UIPasteControl`: `paste(itemProviders:)`
        }
    }

    // MARK: Scrolling

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let surface else { return }
        switch pan.state {
        case .began:
            scrollRemainder = 0
            editMenu.dismissMenu()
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
    static let height: CGFloat = 44
    private let onTap: (TerminalAccessoryKey) -> Void
    private var buttons: [TerminalAccessoryKey: UIButton] = [:]
    private var pasteControl: UIPasteControl?
    /// Where the paste control delivers (the terminal view).
    weak var pasteTarget: (UIResponder & UIPasteConfigurationSupporting)? {
        didSet { pasteControl?.target = pasteTarget }
    }
    var controlArmed = false {
        didSet { buttons[.control]?.isSelected = controlArmed }
    }
    var localize: (String) -> String = { $0 } {
        didSet {
            for (key, button) in buttons { button.accessibilityLabel = localize(key.accessibilityKey) }
            pasteControl?.accessibilityLabel = localize(TerminalAccessoryKey.paste.accessibilityKey)
        }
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
            if key == .paste {
                let configuration = UIPasteControl.Configuration()
                configuration.displayMode = .iconOnly
                configuration.cornerStyle = .medium
                let control = UIPasteControl(configuration: configuration)
                control.accessibilityLabel = key.accessibilityKey
                pasteControl = control
                stack.addArrangedSubview(control)
                continue
            }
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
