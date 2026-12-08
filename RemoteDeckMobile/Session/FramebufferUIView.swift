import UIKit
import QuartzCore
import RemoteDeckCore
import RFBKit

/// The remote screen on iOS (Design › Screen session on iOS): a `UIView` backed by a `CAMetalLayer`, drawn
/// by `FramebufferRenderer` (shared with the Mac) on a display link that runs only while a frame is owed
/// (`FramebufferRedrawState`) and stops while the app is in the background, where iOS refuses GPU work.
///
/// Input goes through `TouchInputController`: touches (trackpad or direct mode), a pinch that zooms around
/// the fingers, a three-finger pan, the hardware keyboard (every key, ⌘ chords included, goes to the
/// remote) and the software keyboard with its key row (sticky ⌃ ⌥ ⌘ ⇧). The view is first responder for
/// the whole session; the software keyboard shows only on request (`showsSoftwareKeyboard`): an empty
/// `inputView` keeps it down while the hardware keyboard still reaches the view.
///
/// The server sends the pointer's shape apart from the picture (RFBKit asks for the cursor
/// pseudo-encoding), so the view draws its own arrow where the remote pointer is.
final class FramebufferUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    let input = TouchInputController()

    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }   // swiftlint:disable:this force_cast

    var renderer: FramebufferRenderer? {
        didSet {
            guard renderer !== oldValue else { return }
            oldValue?.onChange = nil
            renderer?.onChange = { [weak self] in
                guard let self else { return }
                self.redraw.contentChanged()
                // A smaller remote screen (DesktopSize, resolution adaptation) keeps the pointer on it.
                if let geometry = self.geometry { self.input.clampCursor(to: geometry) }
                self.updateCursorMarker()
            }
            metalLayer.device = renderer?.device
            redraw.contentChanged()
        }
    }

    /// Fit or actual size; a change starts unzoomed.
    var scalingMode: ScalingMode {
        get { redraw.scalingMode }
        set {
            guard newValue != redraw.scalingMode else { return }
            redraw.setScalingMode(newValue)
            setZoom(1, offset: .zero)
        }
    }

    /// Pinch zoom over the scaling mode (`FramebufferZoom.range`).
    private(set) var zoom: CGFloat = 1
    /// Called when the zoom changes (the toolbar offers "Actual zoom" while zoomed).
    var onZoomChange: ((CGFloat) -> Void)?
    /// Called when the software keyboard shows or hides (the toolbar's keyboard button).
    var onSoftwareKeyboardChange: ((Bool) -> Void)?
    /// The view took or gave back the keyboard (`SessionModel.inputStateChanged`: an automatic
    /// reconnect takes it back only if the view had it).
    var onCaptureChange: ((Bool) -> Void)?
    /// Frames drawn, for tests.
    private(set) var drawCount = 0
    var isDisplayLinkRunning: Bool { displayLink.map { !$0.isPaused } ?? false }

    /// The software keyboard with the key row; off, the view keeps the hardware keyboard only.
    var showsSoftwareKeyboard = false {
        didSet {
            guard showsSoftwareKeyboard != oldValue else { return }
            reloadInputViews()
            if showsSoftwareKeyboard, !isFirstResponder { _ = becomeFirstResponder() }
            onSoftwareKeyboardChange?(showsSoftwareKeyboard)
        }
    }

    var localize: (String) -> String = { $0 } {
        didSet {
            accessoryBar.localize = localize
            inlineAccessoryBar.localize = localize
        }
    }

    private var displayLink: CADisplayLink?
    private var redraw = FramebufferRedrawState() {
        didSet { displayLink?.isPaused = redraw.isPaused }
    }
    private var appObservers: [any NSObjectProtocol] = []
    private var repeatTimer: Timer?
    private var pinchStart: CGFloat = 1
    private let cursorMarker = UIImageView()
    private lazy var accessoryBar = ScreenAccessoryBar { [weak self] key in self?.input.accessory(key) }
    /// The same key row, for the layout to place in the Duo's tabletop posture (`usesInlineAccessory`).
    /// It ends with a Hide Keyboard key: in tabletop the navigation bar is hidden and the keys cover the panel.
    private(set) lazy var inlineAccessoryBar = ScreenAccessoryBar(
        onTap: { [weak self] key in self?.input.accessory(key) },
        onHideKeyboard: { [weak self] in self?.showsSoftwareKeyboard = false })

    /// Tabletop posture (iPhone Duo half open): iOS would lift the keyboard's accessory into the fold, so the
    /// keyboard gets none and the layout draws `inlineAccessoryBar` on the keys instead.
    var usesInlineAccessory = false {
        didSet {
            guard usesInlineAccessory != oldValue else { return }
            if isFirstResponder { reloadInputViews() }
        }
    }
    /// Keeps the software keyboard down while the view is first responder.
    private let noKeyboard = UIView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        metalLayer.pixelFormat = FramebufferRenderer.drawableFormat
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self   // two fingers only: never takes over a three-finger pan
        // iPad trackpad or mouse: the system pointer is hidden over the screen (the remote arrow is drawn
        // instead) and drives the remote pointer where it is.
        addInteraction(UIPointerInteraction(delegate: self))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []   // scroll events only: fingers stay with the touch handling
        addGestureRecognizer(scroll)
        addGestureRecognizer(pinch)   // cancels the touches it takes: no stray click or scroll
        let arrow = UIImage(systemName: "cursorarrow", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))
        cursorMarker.image = arrow?.withTintColor(.white, renderingMode: .alwaysOriginal)
        cursorMarker.layer.shadowColor = UIColor.black.cgColor
        cursorMarker.layer.shadowOpacity = 0.9
        cursorMarker.layer.shadowRadius = 1.5
        cursorMarker.layer.shadowOffset = .zero
        cursorMarker.isHidden = true
        cursorMarker.isUserInteractionEnabled = false
        addSubview(cursorMarker)
        input.onPan = { [weak self] delta in self?.pan(by: delta) }
        input.onCursorChange = { [weak self] _ in self?.cursorMoved() }
        input.onStickyChange = { [weak self] sticky in
            self?.accessoryBar.sticky = sticky
            self?.inlineAccessoryBar.sticky = sticky
        }
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: FramebufferUIView, _) in view.updateDrawableSize() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Drawing

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
        // A new size (rotation, fold) keeps the zoom but brings the offset back within reach.
        if let geometry { redraw.setScrollOffset(FramebufferZoom.clamped(redraw.scrollOffset, in: geometry)) }
        updateCursorMarker()
    }

    private func updateDrawableSize() {
        let scale = window?.screen.scale ?? traitCollection.displayScale
        metalLayer.contentsScale = scale
        redraw.setBackingScale(scale)
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if size != metalLayer.drawableSize { metalLayer.drawableSize = size }
        redraw.setDrawableSize(size)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()   // it retains the view
        displayLink = nil
        appObservers.forEach(NotificationCenter.default.removeObserver)
        appObservers = []
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(displayLinkFired(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.isPaused = redraw.isPaused
        link.add(to: .main, forMode: .common)
        displayLink = link
        observeApplication()
        redraw.setVisible(UIApplication.shared.applicationState != .background)
        updateDrawableSize()
    }

    /// No GPU work in the background; nothing held on the remote once the app stops being active.
    private func observeApplication() {
        let center = NotificationCenter.default
        let observe = { (name: Notification.Name, action: @escaping @MainActor (FramebufferUIView) -> Void) in
            self.appObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(UIApplication.didEnterBackgroundNotification) { $0.redraw.setVisible(false) }
        observe(UIApplication.willEnterForegroundNotification) { $0.redraw.setVisible(true) }
        observe(UIApplication.willResignActiveNotification) { $0.releaseHeldInput() }
    }

    /// The current placement of the framebuffer, `nil` before its size is known.
    var geometry: FramebufferGeometry? {
        guard let size = renderer?.framebufferSize else { return nil }
        let scale = redraw.backingScale
        let viewSize = CGSize(width: redraw.drawableSize.width / scale, height: redraw.drawableSize.height / scale)
        return FramebufferGeometry(remoteWidth: size.width, remoteHeight: size.height, viewSize: viewSize,
                                   backingScale: scale, mode: scalingMode, scrollOffset: redraw.scrollOffset,
                                   zoom: zoom)
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        if redraw.needsRedraw {
            let drawn = draw()
            redraw.tick(drawSucceeded: drawn)
        } else {
            link.isPaused = true
        }
    }

    private func draw() -> Bool {
        guard let renderer, metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0 else { return true }
        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = renderer.render(to: drawable.texture, geometry: geometry) else { return false }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        drawCount += 1
        return true
    }

    // MARK: Zoom, pan, pointer marker

    /// Back to the scaling mode's own size.
    func resetZoom() {
        setZoom(1, offset: .zero)
    }

    private func setZoom(_ newZoom: CGFloat, offset: CGPoint) {
        let changed = newZoom != zoom
        zoom = newZoom
        redraw.setScrollOffset(offset)
        redraw.contentChanged()
        updateCursorMarker()
        if changed { onZoomChange?(zoom) }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer is UIPinchGestureRecognizer else { return super.gestureRecognizerShouldBegin(recognizer) }
        return recognizer.numberOfTouches <= 2   // a trackpad pinch reports no touch
    }

    /// The remote image, where the system pointer gives way to the remote arrow; nil before the first frame.
    private func remoteContent(containing point: CGPoint) -> Bool {
        guard let geometry else { return false }
        return geometry.contentRect.contains(point)
    }

    /// Over the remote image only: before the first frame and over the letterbox the system pointer shows.
    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest,
                            defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        guard let geometry, geometry.contentRect.contains(request.location) else { return nil }
        return UIPointerRegion(rect: geometry.contentRect, identifier: "remote-screen" as NSString)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        .hidden()
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        // An Apple Pencil hovering is not a pointer: its touches stay relative, like a finger's.
        guard recognizer.zOffset == 0 else { return }
        let point = recognizer.location(in: self)
        guard remoteContent(containing: point) else { return }
        input.pointerMoved(to: point, geometry: geometry)
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            let delta = recognizer.translation(in: self)
            recognizer.setTranslation(.zero, in: self)
            input.pointerScrolled(by: CGVector(dx: delta.x, dy: delta.y), at: recognizer.location(in: self),
                                  began: recognizer.state == .began, geometry: geometry)
        default:
            break
        }
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchStart = zoom
            input.touchesCancelled()
        case .changed, .ended:
            guard let geometry else { return }
            let target = min(max(pinchStart * recognizer.scale, FramebufferZoom.range.lowerBound),
                             FramebufferZoom.range.upperBound)
            let offset = FramebufferZoom.offset(zoomingTo: target, around: recognizer.location(in: self), from: geometry)
            setZoom(target, offset: offset)
        default:
            break
        }
    }

    private func pan(by delta: CGVector) {
        guard let geometry else { return }
        redraw.setScrollOffset(FramebufferZoom.offset(panning: delta, from: redraw.scrollOffset, in: geometry))
        updateCursorMarker()
    }

    /// The trackpad pointer pulls a zoomed screen along when it reaches an edge.
    private func cursorMoved() {
        // Zoomed, or Actual size larger than the view: either way part of the screen is out of sight.
        if input.mode == .trackpad, let geometry, let cursor = input.cursor,
           geometry.contentRect.width > geometry.viewSize.width || geometry.contentRect.height > geometry.viewSize.height {
            let point = geometry.viewPoint(forRemotePoint: cursor)
            let offset = FramebufferZoom.offset(revealing: point, margin: 24, from: redraw.scrollOffset, in: geometry)
            if offset != redraw.scrollOffset { redraw.setScrollOffset(offset) }
        }
        updateCursorMarker()
    }

    /// The arrow's tip on the remote pointer.
    private func updateCursorMarker() {
        guard let geometry, let cursor = input.cursor, let size = cursorMarker.image?.size else {
            cursorMarker.isHidden = true
            return
        }
        let point = geometry.viewPoint(forRemotePoint: cursor)
        cursorMarker.isHidden = false
        cursorMarker.frame = CGRect(x: point.x - size.width * 0.28, y: point.y - size.height * 0.12,
                                    width: size.width, height: size.height)
    }

    // MARK: Touches

    /// The finger of a one-finger gesture, to tell it from another finger landing as it lifts.
    private var oneTouch: UITouch?
    /// Fingers whose gesture `reportChanged` already ended; their own `touchesEnded` is ignored.
    private var endedEarly: Set<ObjectIdentifier> = []

    /// Pointer clicks in progress (iPad trackpad or mouse), with the button each one pressed.
    private var pointerPresses: [ObjectIdentifier: PointerButton] = [:]

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A touch takes the hardware keyboard back (after a sheet, or a keyboard dismissed).
        if !isFirstResponder { _ = becomeFirstResponder() }
        let fingers = pointerTouches(touches, event: event) { touch in
            // A click on the letterbox, or before the first frame, is not a click on the remote screen.
            guard remoteContent(containing: touch.location(in: self)) else { return }
            let button: PointerButton = event?.buttonMask.contains(.secondary) == true ? .right : .left
            pointerPresses[ObjectIdentifier(touch)] = button
            input.pointerButton(button, down: true, at: touch.location(in: self), geometry: geometry)
        }
        if !fingers.isEmpty { reportChanged(fingers, event: event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let fingers = pointerTouches(touches, event: event) { touch in
            // A drag that started on the remote screen follows the pointer (clamped at the edges).
            guard pointerPresses[ObjectIdentifier(touch)] != nil else { return }
            input.pointerMoved(to: touch.location(in: self), geometry: geometry)
        }
        if !fingers.isEmpty { reportChanged(fingers, event: event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let touches = pointerTouches(touches, event: event) { touch in releasePointer(touch) }
        guard !touches.isEmpty else { return }
        // A finger whose gesture was already ended when another landed in the same event.
        let lifted = touches.filter { endedEarly.remove(ObjectIdentifier($0)) == nil }
        if let oneTouch, lifted.contains(oneTouch) { self.oneTouch = nil }
        guard !lifted.isEmpty else { return }
        let remaining = activeTouches(event).subtracting(lifted)
        input.touchesEnded(remaining: remaining.count, centroid: centroid(lifted),
                           time: lifted.first?.timestamp ?? 0, geometry: geometry)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let fingers = pointerTouches(touches, event: event) { touch in releasePointer(touch) }
        guard !fingers.isEmpty else { return }
        oneTouch = nil
        endedEarly.removeAll()
        input.touchesCancelled()
    }

    private func reportChanged(_ touches: Set<UITouch>, event: UIEvent?) {
        let active = activeTouches(event).union(touches.filter { $0.phase != .ended && $0.phase != .cancelled })
        if active.count == 1, let only = active.first {
            if let tracked = oneTouch, tracked !== only, !active.contains(tracked) {
                // One finger lifted as another landed: the first one's gesture ends before the new one
                // starts (else the pointer jumps to the new finger, or a direct-mode drag starts).
                endedEarly.insert(ObjectIdentifier(tracked))
                input.touchesEnded(remaining: 0, centroid: tracked.location(in: self),
                                   time: only.timestamp, geometry: geometry)
            }
            oneTouch = only
        } else if active.count > 1 {
            oneTouch = nil
        }
        input.touchesChanged(count: active.count, centroid: centroid(active),
                             time: touches.first?.timestamp ?? 0, geometry: geometry)
    }

    /// This view's fingers still on the glass (a trackpad or mouse click is not a finger).
    private func activeTouches(_ event: UIEvent?) -> Set<UITouch> {
        (event?.allTouches ?? []).filter {
            $0.view === self && $0.type != .indirectPointer && $0.phase != .ended && $0.phase != .cancelled
        }
    }

    /// Hands each pointer click to `handle` and returns the fingers.
    private func pointerTouches(_ touches: Set<UITouch>, event: UIEvent?, _ handle: (UITouch) -> Void) -> Set<UITouch> {
        var fingers: Set<UITouch> = []
        for touch in touches {
            if touch.type == .indirectPointer { handle(touch) } else { fingers.insert(touch) }
        }
        return fingers
    }

    private func releasePointer(_ touch: UITouch) {
        guard let button = pointerPresses.removeValue(forKey: ObjectIdentifier(touch)) else { return }
        input.pointerButton(button, down: false, at: touch.location(in: self), geometry: geometry)
    }

    private func centroid(_ touches: Set<UITouch>) -> CGPoint {
        guard !touches.isEmpty else { return .zero }
        let points = touches.map { $0.location(in: self) }
        return CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                       y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { showsSoftwareKeyboard ? nil : noKeyboard }
    override var inputAccessoryView: UIView? { showsSoftwareKeyboard && !usesInlineAccessory ? accessoryBar : nil }
    /// No three-finger undo/redo: three fingers pan the remote screen.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        releaseHeldInput()
        onCaptureChange?(false)
        if showsSoftwareKeyboard {
            showsSoftwareKeyboard = false
        }
        return true
    }

    /// Every key goes to the remote: none goes on to the system (no ⌘ shortcut is taken locally).
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else { unhandled.insert(press); continue }
            input.hardwareKeyDown(usage: key.keyCode.rawValue, characters: key.characters,
                                  charactersIgnoringModifiers: key.charactersIgnoringModifiers)
        }
        restartRepeat()
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releasePresses(presses, event: event, cancelled: false)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releasePresses(presses, event: event, cancelled: true)
    }

    private func releasePresses(_ presses: Set<UIPress>, event: UIPressesEvent?, cancelled: Bool) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else { unhandled.insert(press); continue }
            input.hardwareKeyUp(usage: key.keyCode.rawValue)
        }
        if input.repeatingKey == nil { stopRepeat() }
        guard !unhandled.isEmpty else { return }
        if cancelled { super.pressesCancelled(unhandled, with: event) } else { super.pressesEnded(unhandled, with: event) }
    }

    /// iOS does not repeat a held hardware key: the view does, as macOS would (0.4 s, then 20 per second).
    private func restartRepeat() {
        stopRepeat()
        guard input.repeatingKey != nil else { return }
        let timer = Timer(fire: Date(timeIntervalSinceNow: 0.4), interval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.input.repeatHeldKey() }
        }
        RunLoop.main.add(timer, forMode: .common)
        repeatTimer = timer
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func releaseHeldInput() {
        stopRepeat()
        pointerPresses = [:]
        input.releaseAll()
    }

    // MARK: UIKeyInput / UITextInputTraits (software keyboard)

    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    var inlinePredictionType: UITextInlinePredictionType = .no

    func insertText(_ text: String) {
        input.typeText(text)
    }

    func deleteBackward() {
        input.deleteBackward()
    }
}

extension FramebufferUIView: SessionSurface {
    /// First frame: the view takes the hardware keyboard (the software one stays down until asked for).
    func startCapture() {
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onCaptureChange?(true)
        return true
    }

    /// The session stopped with the screen kept (a banner): everything held is released.
    func releaseCapture() {
        releaseHeldInput()
        if isFirstResponder { _ = resignFirstResponder() }
    }

    /// The screen goes away: the releases are sent before the connection closes.
    func tearDownInput() {
        releaseHeldInput()
        appObservers.forEach(NotificationCenter.default.removeObserver)
        appObservers = []
    }
}

/// The row above the software keyboard: sticky ⌃ ⌥ ⌘ ⇧, then Esc, Tab and the arrows.
@MainActor
final class ScreenAccessoryBar: UIInputView {
    static let height: CGFloat = 44
    private var buttons: [ScreenAccessoryKey: UIButton] = [:]

    var sticky: MacModifierFlags = [] {
        didSet {
            for (key, button) in buttons {
                guard let flag = key.stickyFlag else { continue }
                button.isSelected = sticky.contains(flag)
            }
        }
    }

    private var hideKeyboardButton: UIButton?

    var localize: (String) -> String = { $0 } {
        didSet {
            for (key, button) in buttons { button.accessibilityLabel = localize(key.accessibilityKey) }
            hideKeyboardButton?.accessibilityLabel = localize("screen_hide_keyboard")
        }
    }

    /// `onHideKeyboard`: a last key that puts the software keyboard away (the tabletop row).
    init(onTap: @escaping (ScreenAccessoryKey) -> Void, onHideKeyboard: (() -> Void)? = nil) {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.distribution = .fillProportionally
        for key in ScreenAccessoryKey.allCases {
            let button = Self.makeButton(key, onTap: onTap)
            buttons[key] = button
            stack.addArrangedSubview(button)
        }
        if let onHideKeyboard {
            var configuration = UIButton.Configuration.gray()
            configuration.cornerStyle = .medium
            configuration.image = UIImage(systemName: "keyboard.chevron.compact.down")
            let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in onHideKeyboard() })
            hideKeyboardButton = button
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
            heightAnchor.constraint(equalToConstant: Self.height),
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

    func button(for key: ScreenAccessoryKey) -> UIButton? { buttons[key] }
    var hidesKeyboardButton: UIButton? { hideKeyboardButton }

    private static func makeButton(_ key: ScreenAccessoryKey, onTap: @escaping (ScreenAccessoryKey) -> Void) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        if let title = key.title {
            var attributes = AttributeContainer()
            attributes.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .medium)
            configuration.attributedTitle = AttributedString(title, attributes: attributes)
        }
        if let symbol = key.symbol { configuration.image = UIImage(systemName: symbol) }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in onTap(key) })
        if key.stickyFlag != nil {
            button.changesSelectionAsPrimaryAction = false
            button.configurationUpdateHandler = { button in
                var updated = button.configuration
                updated?.baseBackgroundColor = button.isSelected ? .tintColor : nil
                updated?.baseForegroundColor = button.isSelected ? .white : nil
                button.configuration = updated
            }
        }
        button.accessibilityLabel = key.accessibilityKey
        button.isExclusiveTouch = true   // a tap here never reaches the remote screen
        return button
    }
}
