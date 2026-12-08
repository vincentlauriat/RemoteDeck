import CoreGraphics
import Foundation
import RemoteDeckCore
import RFBKit

/// The iOS screen session's input (Design › Screen session on iOS): touches, the hardware keyboard, the
/// software keyboard and the key row, turned into RFB messages through one `InputTranslator`, so a key
/// held on the keyboard is carried by a click and nothing is ever left down. Pure: the view hands it
/// finger counts, positions and timestamps, and key usages; it never touches UIKit.
///
/// Touch, trackpad mode (the default):
/// - one finger moves the remote pointer by its own travel (view points ÷ the geometry's scale, so a swipe
///   across the view crosses the visible part of the screen); a tap clicks where the pointer is;
/// - tap, then touch again at once and drag: a drag with the button held (lifting at once: a double click);
/// - two fingers: a tap is a right click, a drag scrolls (natural direction, like a Mac trackpad);
/// - three fingers drag the zoomed screen (`onPan`), whatever the mode.
///
/// Touch, direct mode: the finger is the pointer. A tap clicks under it; moving past `tapSlop` presses the
/// button where the finger landed and drags. Two fingers scroll and right-click there, three pan.
///
/// The button is pressed only once a touch is known to be a one-finger drag, so a second finger landing
/// never leaves a stray click. Pinch zoom is the view's (a gesture recognizer, which cancels the touches).
///
/// Keys: hardware keys by HID usage (`HIDKeyboard`), with their own modifiers; typed text (software
/// keyboard) one key per character; the key row's ⌃ ⌥ ⌘ ⇧ are sticky, sent with the next key or click
/// only, then released.
@MainActor
final class TouchInputController {
    enum Mode: Equatable {
        case trackpad, direct
    }

    /// Messages to send, in order (`SessionModel.sendInput`).
    var onInput: (([ClientMessage]) -> Void)?
    /// Three-finger drag: the content follows the fingers by this many view points.
    var onPan: ((CGVector) -> Void)?
    /// The remote pointer moved (remote pixels): the view draws its marker and keeps it in sight.
    var onCursorChange: ((CGPoint) -> Void)?
    /// The sticky modifiers changed (the key row shows them).
    var onStickyChange: ((MacModifierFlags) -> Void)?

    /// Changing mode drops the gesture in progress (a held button is released).
    var mode: Mode = .trackpad {
        didSet { if mode != oldValue { cancelTouches() } }
    }

    /// Which keysyms ⌘ and ⌥ are sent as (the machine kind). Changing it releases what is held.
    var profile: ModifierProfile {
        get { translator.profile }
        set {
            guard newValue != translator.profile else { return }
            emit(translator.releaseAll())
            resetKeys()
            translator = InputTranslator(profile: newValue)
        }
    }

    /// Points a finger may travel and still tap.
    static let tapSlop: CGFloat = 10
    /// Longest touch that is still a tap (trackpad mode; in direct mode any still touch clicks).
    static let tapMaxDuration: TimeInterval = 0.3
    /// A touch this soon after a tap, near it, starts a drag (trackpad mode).
    static let doubleTapInterval: TimeInterval = 0.35
    static let doubleTapDistance: CGFloat = 40
    /// Key code of a character typed on the software keyboard (outside `kVK_*`, see `HIDKeyboard`).
    static let softKeyCode: UInt16 = 0xFFFF

    private(set) var translator: InputTranslator
    /// The remote pointer (remote pixels); placed at the centre of the screen by the first touch.
    private(set) var cursor: CGPoint?
    /// Armed by the key row, released after the next key or click.
    private(set) var stickyModifiers: MacModifierFlags = []
    /// The hardware key that auto-repeats while held (`repeatHeldKey`).
    private(set) var repeatingKey: KeyInput?

    private struct OneFinger {
        var start: CGPoint
        var last: CGPoint
        var startTime: TimeInterval
        var moved = false
        var pressed = false
    }

    private struct MultiFinger {
        var count: Int
        var last: CGPoint
        var startTime: TimeInterval
        var travel: CGFloat = 0
        var scrollStarted = false
        /// Fingers were added after the gesture began: no longer a tap.
        var grew = false
    }

    private enum Gesture {
        case idle
        case one(OneFinger)
        case multi(MultiFinger)
        /// Fingers lifting after a multi-finger gesture: nothing until all are up.
        case finishing
    }

    private var gesture: Gesture = .idle
    private var lastTap: (time: TimeInterval, point: CGPoint)?
    private var heldModifierUsages: Set<Int> = []
    private var capsLock = false
    /// Hardware keys sent down, by HID usage.
    private var hardwareKeys: [Int: KeyInput] = [:]

    init(profile: ModifierProfile = .appleRemoteDesktop) {
        translator = InputTranslator(profile: profile)
    }

    /// The modifiers held on the keyboard plus the sticky ones.
    var modifierFlags: MacModifierFlags {
        HIDKeyboard.modifierFlags(held: heldModifierUsages, capsLock: capsLock).union(stickyModifiers)
    }

    var buttonHeld: Bool { translator.buttonMask != 0 }

    // MARK: Touches

    /// Fingers landed or moved: `count` are down now, around `centroid` (view points).
    func touchesChanged(count: Int, centroid: CGPoint, time: TimeInterval, geometry: FramebufferGeometry?) {
        guard count > 0 else { return }
        switch gesture {
        case .idle:
            if count == 1 {
                beginOne(at: centroid, time: time, geometry: geometry)
            } else {
                gesture = .multi(MultiFinger(count: count, last: centroid, startTime: time))
            }
        case .one(var finger):
            if count >= 2 {
                if finger.pressed {
                    emit(translator.pointerButton(.left, down: false, at: nil, modifierFlags: modifierFlags))
                    consumeSticky()
                }
                lastTap = nil
                gesture = .multi(MultiFinger(count: count, last: centroid, startTime: time))
            } else {
                moveOne(&finger, to: centroid, geometry: geometry)
                gesture = .one(finger)
            }
        case .multi(var multi):
            if count != multi.count {
                // A finger added or lifted: the centroid jumps, so start again from here.
                if count > multi.count { multi.grew = true }
                multi.count = count
                multi.last = centroid
            } else {
                let delta = CGVector(dx: centroid.x - multi.last.x, dy: centroid.y - multi.last.y)
                multi.last = centroid
                multi.travel += hypot(delta.dx, delta.dy)
                if count == 2 {
                    scroll(delta, at: centroid, began: !multi.scrollStarted, geometry: geometry)
                    multi.scrollStarted = true
                } else {
                    onPan?(delta)
                }
            }
            gesture = .multi(multi)
        case .finishing:
            break
        }
    }

    /// Fingers lifted; `remaining` are still down. `centroid`: where the lifted ones were.
    func touchesEnded(remaining: Int, centroid: CGPoint, time: TimeInterval, geometry: FramebufferGeometry?) {
        switch gesture {
        case .one(var finger):
            moveOne(&finger, to: centroid, geometry: geometry)
            finishOne(finger, at: centroid, time: time, geometry: geometry)
            gesture = remaining == 0 ? .idle : .finishing
        case .multi(let multi):
            if multi.count == 2, !multi.grew, multi.travel <= Self.tapSlop,
               time - multi.startTime <= Self.tapMaxDuration {
                rightClick(at: centroid, geometry: geometry)
            }
            gesture = remaining == 0 ? .idle : .finishing
        case .finishing:
            if remaining == 0 { gesture = .idle }
        case .idle:
            break
        }
    }

    /// The system took the touches (the pinch recognizer, an alert): a held button is released.
    func touchesCancelled() {
        cancelTouches()
    }

    private func cancelTouches() {
        if case .one(let finger) = gesture, finger.pressed {
            emit(translator.pointerButton(.left, down: false, at: nil, modifierFlags: modifierFlags))
            consumeSticky()
        }
        gesture = .idle
        lastTap = nil
    }

    private func beginOne(at point: CGPoint, time: TimeInterval, geometry: FramebufferGeometry?) {
        var finger = OneFinger(start: point, last: point, startTime: time)
        if mode == .trackpad, let lastTap, time - lastTap.time <= Self.doubleTapInterval,
           hypot(point.x - lastTap.point.x, point.y - lastTap.point.y) <= Self.doubleTapDistance,
           let position = trackpadCursor(geometry) {
            // Tap, then touch again: the button goes down now (a drag, or a double click if lifted at once).
            finger.pressed = true
            emit(translator.pointerButton(.left, down: true, at: location(position), modifierFlags: modifierFlags))
        }
        lastTap = nil
        gesture = .one(finger)
    }

    private func moveOne(_ finger: inout OneFinger, to point: CGPoint, geometry: FramebufferGeometry?) {
        let delta = CGVector(dx: point.x - finger.last.x, dy: point.y - finger.last.y)
        finger.last = point
        if !finger.moved, hypot(point.x - finger.start.x, point.y - finger.start.y) > Self.tapSlop {
            finger.moved = true
        }
        guard let geometry, geometry.scale > 0 else { return }
        switch mode {
        case .trackpad:
            guard delta.dx != 0 || delta.dy != 0, let position = trackpadCursor(geometry) else { return }
            moveCursor(to: CGPoint(x: position.x + delta.dx / geometry.scale, y: position.y + delta.dy / geometry.scale),
                       geometry: geometry)
        case .direct:
            guard finger.moved else { return }
            if !finger.pressed, let start = pixel(finger.start, geometry: geometry, clamping: false) {
                moveCursor(to: start, geometry: geometry)
                finger.pressed = true
                emit(translator.pointerButton(.left, down: true, at: location(start), modifierFlags: modifierFlags))
            }
            if finger.pressed, let here = pixel(point, geometry: geometry, clamping: true) {
                moveCursor(to: here, geometry: geometry)
            }
        }
    }

    private func finishOne(_ finger: OneFinger, at point: CGPoint, time: TimeInterval, geometry: FramebufferGeometry?) {
        if finger.pressed {
            emit(translator.pointerButton(.left, down: false, at: cursor.map(location), modifierFlags: modifierFlags))
            consumeSticky()
            return
        }
        guard !finger.moved else { return }
        switch mode {
        case .trackpad:
            guard time - finger.startTime <= Self.tapMaxDuration, let position = trackpadCursor(geometry) else { return }
            click(.left, at: position)
            lastTap = (time, point)
        case .direct:
            guard let geometry, let target = pixel(point, geometry: geometry, clamping: false) else { return }
            moveCursor(to: target, geometry: geometry)
            click(.left, at: target)
        }
    }

    private func rightClick(at centroid: CGPoint, geometry: FramebufferGeometry?) {
        switch mode {
        case .trackpad:
            guard let position = trackpadCursor(geometry) else { return }
            click(.right, at: position)
        case .direct:
            guard let geometry, let target = pixel(centroid, geometry: geometry, clamping: false) else { return }
            moveCursor(to: target, geometry: geometry)
            click(.right, at: target)
        }
    }

    private func scroll(_ delta: CGVector, at centroid: CGPoint, began: Bool, geometry: FramebufferGeometry?) {
        let position: CGPoint?
        switch mode {
        case .trackpad: position = trackpadCursor(geometry)
        case .direct: position = geometry.flatMap { pixel(centroid, geometry: $0, clamping: true) }
        }
        guard let position else { return }
        // Fingers down (dy > 0) move the content down, toward the top: AppKit's positive scrolling delta.
        emit(translator.scroll(deltaX: delta.dx, deltaY: delta.dy, precise: true, phaseBegan: began,
                               at: location(position), modifierFlags: modifierFlags))
        if mode == .direct, position != cursor {
            cursor = position
            onCursorChange?(position)
        }
    }

    private func click(_ button: PointerButton, at position: CGPoint) {
        let flags = modifierFlags
        emit(translator.pointerButton(button, down: true, at: location(position), modifierFlags: flags))
        emit(translator.pointerButton(button, down: false, at: location(position), modifierFlags: flags))
        consumeSticky()
    }

    /// The pointer, placed at the centre of the remote screen the first time.
    private func trackpadCursor(_ geometry: FramebufferGeometry?) -> CGPoint? {
        if cursor == nil, let geometry, geometry.remoteWidth > 0, geometry.remoteHeight > 0 {
            let centre = CGPoint(x: (geometry.remoteWidth / 2), y: (geometry.remoteHeight / 2))
            cursor = centre
            emit(translator.pointerMoved(to: location(centre)))
            onCursorChange?(centre)
        }
        return cursor
    }

    /// The remote screen got smaller: the pointer is brought back onto it (no message: the next move or
    /// click carries the new position).
    func clampCursor(to geometry: FramebufferGeometry) {
        guard let cursor, geometry.remoteWidth > 0, geometry.remoteHeight > 0 else { return }
        let clamped = CGPoint(x: min(cursor.x, CGFloat(geometry.remoteWidth - 1)),
                              y: min(cursor.y, CGFloat(geometry.remoteHeight - 1)))
        guard clamped != cursor else { return }
        self.cursor = clamped
        onCursorChange?(clamped)
    }

    private func moveCursor(to point: CGPoint, geometry: FramebufferGeometry) {
        let clamped = CGPoint(x: min(max(point.x, 0), CGFloat(max(geometry.remoteWidth - 1, 0))),
                              y: min(max(point.y, 0), CGFloat(max(geometry.remoteHeight - 1, 0))))
        guard clamped != cursor else { return }
        cursor = clamped
        emit(translator.pointerMoved(to: location(clamped), modifierFlags: modifierFlags))
        onCursorChange?(clamped)
    }

    private func pixel(_ point: CGPoint, geometry: FramebufferGeometry, clamping: Bool) -> CGPoint? {
        geometry.pointerPixel(forViewPoint: point, clampingOutside: clamping).map { CGPoint(x: $0.x, y: $0.y) }
    }

    private func location(_ point: CGPoint) -> PointerLocation {
        PointerLocation(x: UInt16(clamping: Int(point.x.rounded(.down))), y: UInt16(clamping: Int(point.y.rounded(.down))))
    }

    // MARK: Pointer (iPad trackpad or mouse)

    /// The system pointer moved over the screen (hover, or a drag with a button down): the remote pointer
    /// follows it where it is, whatever the touch mode.
    func pointerMoved(to point: CGPoint, geometry: FramebufferGeometry?) {
        guard let geometry, let target = pixel(point, geometry: geometry, clamping: true) else { return }
        moveCursor(to: target, geometry: geometry)
    }

    /// A pointer button went down or up at `point` (view points). Up is always sent.
    func pointerButton(_ button: PointerButton, down: Bool, at point: CGPoint, geometry: FramebufferGeometry?) {
        if let geometry, let target = pixel(point, geometry: geometry, clamping: true) {
            moveCursor(to: target, geometry: geometry)
        }
        guard down || cursor != nil else { return }
        emit(translator.pointerButton(button, down: down, at: cursor.map(location), modifierFlags: modifierFlags))
        if !down { consumeSticky() }
    }

    /// A trackpad's two fingers or a mouse wheel, under the pointer: `delta` in view points, as a finger drag.
    func pointerScrolled(by delta: CGVector, at point: CGPoint, began: Bool, geometry: FramebufferGeometry?) {
        guard let geometry, let target = pixel(point, geometry: geometry, clamping: true) else { return }
        moveCursor(to: target, geometry: geometry)
        emit(translator.scroll(deltaX: delta.dx, deltaY: delta.dy, precise: true, phaseBegan: began,
                               at: location(target), modifierFlags: modifierFlags))
    }

    // MARK: Keys

    /// A hardware key went down (`UIKey`: HID usage and characters). Every key goes to the remote.
    func hardwareKeyDown(usage: Int, characters: String, charactersIgnoringModifiers: String) {
        if usage == HIDKeyboard.capsLockUsage {
            capsLock.toggle()
            emit(translator.flagsChanged(KeyInput(keyCode: HIDKeyboard.macKeyCode(forUsage: usage) ?? 0x39,
                                                  modifierFlags: modifierFlags)))
            return
        }
        if HIDKeyboard.isModifier(usage: usage), let code = HIDKeyboard.macKeyCode(forUsage: usage) {
            heldModifierUsages.insert(usage)
            repeatingKey = nil   // the repeat would go on with other modifiers than the key's
            emit(translator.flagsChanged(KeyInput(keyCode: code, modifierFlags: modifierFlags)))
            return
        }
        let code = HIDKeyboard.macKeyCode(forUsage: usage) ?? HIDKeyboard.unmappedKeyCode(forUsage: usage)
        let key = KeyInput(keyCode: code, characters: characters,
                           charactersIgnoringModifiers: charactersIgnoringModifiers, modifierFlags: modifierFlags)
        hardwareKeys[usage] = key
        repeatingKey = key
        emit(translator.keyDown(key))
    }

    /// A hardware key went up, or the system cancelled it: always released.
    func hardwareKeyUp(usage: Int) {
        if usage == HIDKeyboard.capsLockUsage { return }
        if HIDKeyboard.isModifier(usage: usage), let code = HIDKeyboard.macKeyCode(forUsage: usage) {
            heldModifierUsages.remove(usage)
            repeatingKey = nil   // ⌘Z held, ⌘ released: no plain "z" repeated
            emit(translator.flagsChanged(KeyInput(keyCode: code, modifierFlags: modifierFlags)))
            return
        }
        guard let key = hardwareKeys.removeValue(forKey: usage) else { return }
        if repeatingKey?.keyCode == key.keyCode { repeatingKey = nil }
        emit(translator.keyUp(KeyInput(keyCode: key.keyCode, modifierFlags: modifierFlags)))
        consumeSticky()
    }

    /// The held hardware key once more (key repeat: the remote sees the same key down again).
    func repeatHeldKey() {
        guard var key = repeatingKey else { return }
        key.isRepeat = true
        key.modifierFlags = modifierFlags
        emit(translator.keyDown(key))
    }

    /// Text from the software keyboard: each character pressed and released, with the sticky modifiers
    /// for the first one.
    func typeText(_ text: String) {
        for character in text {
            switch character {
            case "\n", "\r": press(keyCode: 0x24)
            case "\t": press(keyCode: 0x30)
            default: press(keyCode: Self.softKeyCode, characters: String(character))
            }
        }
    }

    func deleteBackward() {
        press(keyCode: 0x33)
    }

    /// A key of the key row: a sticky modifier toggles, the others are pressed and released.
    func accessory(_ key: ScreenAccessoryKey) {
        switch key.effect {
        case .sticky(let flag):
            stickyModifiers.formSymmetricDifference(flag)
            if !stickyModifiers.contains(flag) { emit(translator.syncModifiers(modifierFlags)) }
            onStickyChange?(stickyModifiers)
        case .key(let keyCode):
            press(keyCode: keyCode)
        }
    }

    /// A key of the Keys menu, with its own modifiers on top of those held or armed: they go down with
    /// it and up after it; the held ones stay down, the sticky ones are spent.
    func chord(_ chord: ScreenKeyChord) {
        let flags = modifierFlags.union(chord.modifiers)
        emit(translator.keyDown(KeyInput(keyCode: chord.keyCode, modifierFlags: flags)))
        emit(translator.keyUp(KeyInput(keyCode: chord.keyCode, modifierFlags: flags)))
        emit(translator.syncModifiers(modifierFlags))
        consumeSticky()
    }

    private func press(keyCode: UInt16, characters: String = "") {
        let flags = modifierFlags
        emit(translator.keyDown(KeyInput(keyCode: keyCode, characters: characters,
                                         charactersIgnoringModifiers: characters, modifierFlags: flags)))
        emit(translator.keyUp(KeyInput(keyCode: keyCode, modifierFlags: flags)))
        consumeSticky()
    }

    /// The sticky modifiers served one key or click: released on the remote, disarmed in the row.
    private func consumeSticky() {
        guard !stickyModifiers.isEmpty else { return }
        stickyModifiers = []
        emit(translator.syncModifiers(modifierFlags))
        onStickyChange?(stickyModifiers)
    }

    // MARK: Release

    /// Releases every key, modifier and button held on the remote and forgets the gesture in progress:
    /// on losing focus, going to the background, a teardown. Idempotent.
    func releaseAll() {
        emit(translator.releaseAll())
        resetKeys()
        gesture = .idle
        lastTap = nil
    }

    private func resetKeys() {
        heldModifierUsages = []
        hardwareKeys = [:]
        repeatingKey = nil
        if !stickyModifiers.isEmpty {
            stickyModifiers = []
            onStickyChange?(stickyModifiers)
        }
    }

    private func emit(_ messages: [ClientMessage]) {
        guard !messages.isEmpty else { return }
        onInput?(messages)
    }
}

/// The keys above the software keyboard in a screen session: what a phone keyboard lacks to drive a Mac
/// or a Linux desktop. The modifiers are sticky (`TouchInputController.accessory`).
enum ScreenAccessoryKey: CaseIterable, Hashable {
    case control, option, command, shift, escape, tab, left, down, up, right

    enum Effect: Equatable {
        case sticky(MacModifierFlags)
        case key(UInt16)
    }

    var effect: Effect {
        switch self {
        case .control: .sticky(.control)
        case .option: .sticky(.option)
        case .command: .sticky(.command)
        case .shift: .sticky(.shift)
        case .escape: .key(0x35)
        case .tab: .key(0x30)
        case .left: .key(0x7B)
        case .down: .key(0x7D)
        case .up: .key(0x7E)
        case .right: .key(0x7C)
        }
    }

    /// Text title (the modifiers and named keys) or nil for an SF Symbol (`symbol`).
    var title: String? {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .command: "⌘"
        case .shift: "⇧"
        case .escape: "esc"
        case .tab: "tab"
        case .left, .down, .up, .right: nil
        }
    }

    var symbol: String? {
        switch self {
        case .left: "arrow.left"
        case .down: "arrow.down"
        case .up: "arrow.up"
        case .right: "arrow.right"
        default: nil
        }
    }

    var stickyFlag: MacModifierFlags? {
        if case .sticky(let flag) = effect { return flag }
        return nil
    }

    /// Localization key of the VoiceOver label.
    var accessibilityKey: String {
        switch self {
        case .control: "terminal_key_control"
        case .option: "screen_key_option"
        case .command: "screen_key_command"
        case .shift: "screen_key_shift"
        case .escape: "terminal_key_escape"
        case .tab: "terminal_key_tab"
        case .left: "terminal_key_left"
        case .down: "terminal_key_down"
        case .up: "terminal_key_up"
        case .right: "terminal_key_right"
        }
    }
}

/// The Keys menu of a screen session (Design › Screen session on iOS): keys a phone keyboard lacks, and the
/// chords iOS would take for itself. Ctrl-Alt-Del is for PC desktops (`x11` profile), the Mac's chords for a
/// Mac (`appleRemoteDesktop`).
enum ScreenKeyChord: Hashable, CaseIterable {
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case forwardDelete, home, end, pageUp, pageDown
    case controlAltDelete
    case forceQuit, appSwitcher, spotlight

    static let functionKeys: [ScreenKeyChord] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
    static let navigationKeys: [ScreenKeyChord] = [.forwardDelete, .home, .end, .pageUp, .pageDown]

    /// The chords for this kind of remote machine.
    static func systemChords(for profile: ModifierProfile) -> [ScreenKeyChord] {
        switch profile {
        case .appleRemoteDesktop: [.forceQuit, .appSwitcher, .spotlight]
        case .x11: [.controlAltDelete]
        }
    }

    /// The Mac key code (`kVK_*`) `InputTranslator` takes.
    var keyCode: UInt16 {
        switch self {
        case .f1: 0x7A
        case .f2: 0x78
        case .f3: 0x63
        case .f4: 0x76
        case .f5: 0x60
        case .f6: 0x61
        case .f7: 0x62
        case .f8: 0x64
        case .f9: 0x65
        case .f10: 0x6D
        case .f11: 0x67
        case .f12: 0x6F
        case .forwardDelete, .controlAltDelete: 0x75
        case .home: 0x73
        case .end: 0x77
        case .pageUp: 0x74
        case .pageDown: 0x79
        case .forceQuit: 0x35
        case .appSwitcher: 0x30
        case .spotlight: 0x31
        }
    }

    var modifiers: MacModifierFlags {
        switch self {
        case .controlAltDelete: [.control, .option]
        case .forceQuit: [.option, .command]
        case .appSwitcher, .spotlight: .command
        default: []
        }
    }

    /// A function key's own name, or nil for a localized title (`titleKey`).
    var literalTitle: String? {
        guard let index = Self.functionKeys.firstIndex(of: self) else { return nil }
        return "F\(index + 1)"
    }

    var titleKey: String {
        switch self {
        case .forwardDelete: "screen_key_forward_delete"
        case .home: "screen_key_home"
        case .end: "screen_key_end"
        case .pageUp: "screen_key_page_up"
        case .pageDown: "screen_key_page_down"
        case .controlAltDelete: "screen_key_ctrl_alt_del"
        case .forceQuit: "screen_key_force_quit"
        case .appSwitcher: "screen_key_app_switcher"
        case .spotlight: "screen_key_spotlight"
        default: "screen_keys_function"
        }
    }
}
