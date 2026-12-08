import Testing
import UIKit
import Metal
import RemoteDeckCore
import RFBKit
@testable import RemoteDeckMobile

/// The iOS screen session's touch and key input (T10.5, Design › Screen session on iOS). A 1000×500 remote
/// screen fitted into a 500×250 view: 0.5 point per remote pixel, no letterbox.
@MainActor
struct TouchInputControllerTests {
    private let geometry = FramebufferGeometry(remoteWidth: 1000, remoteHeight: 500,
                                               viewSize: CGSize(width: 500, height: 250), backingScale: 2, mode: .fit)

    private func controller(_ mode: TouchInputController.Mode = .trackpad) -> (TouchInputController, Box) {
        let box = Box()
        let input = TouchInputController()
        input.mode = mode
        input.onInput = { box.messages += $0 }
        input.onPan = { box.pans.append($0) }
        return (input, box)
    }

    private func pointer(_ mask: UInt8, _ x: UInt16, _ y: UInt16) -> ClientMessage {
        .pointerEvent(buttonMask: mask, x: x, y: y)
    }

    // MARK: Trackpad

    @Test func firstTouchPutsThePointerInTheMiddleAndAFingerMovesItByItsTravel() {
        let (input, box) = controller()
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 100), time: 0, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 110, y: 95), time: 0.05, geometry: geometry)
        // 10 points right, 5 up, at 0.5 point per pixel.
        #expect(input.cursor == CGPoint(x: 520, y: 240))
        #expect(box.messages == [pointer(0, 500, 250), pointer(0, 520, 240)])
    }

    @Test func aTapClicksWhereThePointerIs() {
        let (input, box) = controller()
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.1, geometry: geometry)
        #expect(box.messages == [pointer(0, 500, 250), pointer(1, 500, 250), pointer(0, 500, 250)])
    }

    @Test func aSlowTouchDoesNotClick() {
        let (input, box) = controller()
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.8, geometry: geometry)
        // Neither a tap nor a move: nothing reaches the remote, not even the pointer's first placement.
        #expect(box.messages.isEmpty)
    }

    @Test func tapThenTouchAndDragHoldsTheButton() {
        let (input, box) = controller()
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.1, geometry: geometry)
        box.messages = []
        input.touchesChanged(count: 1, centroid: CGPoint(x: 45, y: 40), time: 0.3, geometry: geometry)
        #expect(box.messages == [pointer(1, 500, 250)])
        input.touchesChanged(count: 1, centroid: CGPoint(x: 65, y: 40), time: 0.4, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 65, y: 40), time: 0.5, geometry: geometry)
        #expect(box.messages == [pointer(1, 500, 250), pointer(1, 540, 250), pointer(0, 540, 250)])
        #expect(!input.buttonHeld)
    }

    @Test func aSecondFingerNeverLeavesTheButtonDown() {
        let (input, box) = controller()
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.1, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0.3, geometry: geometry)
        #expect(input.buttonHeld)
        input.touchesChanged(count: 2, centroid: CGPoint(x: 60, y: 40), time: 0.35, geometry: geometry)
        #expect(!input.buttonHeld)
        #expect(box.messages.last == pointer(0, 500, 250))
    }

    @Test func twoFingerTapIsARightClick() {
        let (input, box) = controller()
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesChanged(count: 2, centroid: CGPoint(x: 60, y: 40), time: 0.02, geometry: geometry)
        input.touchesEnded(remaining: 1, centroid: CGPoint(x: 60, y: 40), time: 0.12, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.13, geometry: geometry)
        // No left click from the first finger, one right click (mask 4) at the pointer.
        #expect(box.messages == [pointer(0, 500, 250), pointer(4, 500, 250), pointer(0, 500, 250)])
    }

    @Test func twoFingerDragScrolls() {
        let (input, box) = controller()
        input.touchesChanged(count: 2, centroid: CGPoint(x: 100, y: 100), time: 0, geometry: geometry)
        input.touchesChanged(count: 2, centroid: CGPoint(x: 100, y: 160), time: 0.1, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 100, y: 160), time: 0.2, geometry: geometry)
        // Fingers down 60 points: one wheel step toward the top (button 4, mask 8), no click.
        #expect(box.messages.contains(pointer(8, 500, 250)))
        #expect(!box.messages.contains(pointer(4, 500, 250)))
        #expect(!input.buttonHeld)
    }

    @Test func threeFingersPan() {
        let (input, box) = controller()
        input.touchesChanged(count: 3, centroid: CGPoint(x: 100, y: 100), time: 0, geometry: geometry)
        input.touchesChanged(count: 3, centroid: CGPoint(x: 80, y: 90), time: 0.1, geometry: geometry)
        #expect(box.pans == [CGVector(dx: -20, dy: -10)])
        #expect(box.messages.isEmpty)
    }

    // MARK: Direct

    @Test func directTapClicksUnderTheFinger() {
        let (input, box) = controller(.direct)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 100, y: 50), time: 0.6, geometry: geometry)
        #expect(box.messages == [pointer(0, 200, 100), pointer(1, 200, 100), pointer(0, 200, 100)])
    }

    @Test func directDragPressesWhereTheFingerLanded() {
        let (input, box) = controller(.direct)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 104, y: 50), time: 0.05, geometry: geometry)
        #expect(box.messages.isEmpty)   // within the tap slop: nothing yet
        input.touchesChanged(count: 1, centroid: CGPoint(x: 150, y: 50), time: 0.1, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 150, y: 50), time: 0.2, geometry: geometry)
        #expect(box.messages == [pointer(0, 200, 100), pointer(1, 200, 100), pointer(1, 300, 100), pointer(0, 300, 100)])
    }

    @Test func directSecondFingerBeforeMovingClicksNothing() {
        let (input, box) = controller(.direct)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0, geometry: geometry)
        input.touchesChanged(count: 2, centroid: CGPoint(x: 120, y: 50), time: 0.03, geometry: geometry)
        input.touchesChanged(count: 2, centroid: CGPoint(x: 120, y: 140), time: 0.1, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 120, y: 140), time: 0.2, geometry: geometry)
        #expect(!box.messages.contains { if case .pointerEvent(let mask, _, _) = $0 { mask & 1 != 0 } else { false } })
    }

    // MARK: Cancel and release

    @Test func cancelledTouchesAndModeChangesReleaseTheButton() {
        let (input, box) = controller(.direct)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 150, y: 50), time: 0.1, geometry: geometry)
        #expect(input.buttonHeld)
        input.touchesCancelled()
        #expect(!input.buttonHeld)
        #expect(box.messages.last == pointer(0, 300, 100))

        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 1, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 150, y: 50), time: 1.1, geometry: geometry)
        #expect(input.buttonHeld)
        input.mode = .trackpad
        #expect(!input.buttonHeld)
    }

    /// The plan's done criterion: after the background (or a teardown), nothing stays held on the remote.
    @Test func releaseAllLeavesNoKeyModifierOrButtonHeld() {
        let (input, box) = controller()
        input.hardwareKeyDown(usage: 0xE3, characters: "", charactersIgnoringModifiers: "")   // left ⌘
        input.hardwareKeyDown(usage: 0x04, characters: "a", charactersIgnoringModifiers: "a")
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.1, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0.2, geometry: geometry)
        #expect(input.buttonHeld)
        #expect(!input.translator.heldKeysyms.isEmpty)
        box.messages = []
        input.releaseAll()
        #expect(input.translator.heldKeysyms.isEmpty)
        #expect(!input.buttonHeld)
        #expect(input.repeatingKey == nil)
        let command = ModifierProfile.appleRemoteDesktop.command(right: false)
        #expect(box.messages.contains(.keyEvent(down: false, key: command)))
        #expect(box.messages.contains(.keyEvent(down: false, key: Keysym.forCharacter("a")!)))
        #expect(box.messages.last == pointer(0, 500, 250))
        // Idempotent: nothing more to release.
        box.messages = []
        input.releaseAll()
        #expect(box.messages.isEmpty)
    }

    // MARK: Keys

    @Test func hardwareCommandCReachesTheRemoteAndIsReleased() {
        let (input, box) = controller()
        let command = ModifierProfile.appleRemoteDesktop.command(right: false)
        let c = Keysym.forCharacter("c")!
        input.hardwareKeyDown(usage: 0xE3, characters: "", charactersIgnoringModifiers: "")
        input.hardwareKeyDown(usage: 0x06, characters: "c", charactersIgnoringModifiers: "c")
        input.hardwareKeyUp(usage: 0x06)
        input.hardwareKeyUp(usage: 0xE3)
        #expect(box.messages == [.keyEvent(down: true, key: command), .keyEvent(down: true, key: c),
                                 .keyEvent(down: false, key: c), .keyEvent(down: false, key: command)])
    }

    @Test func aHeldKeyRepeatsAndStopsAtItsRelease() {
        let (input, box) = controller()
        input.hardwareKeyDown(usage: 0x2A, characters: "\u{8}", charactersIgnoringModifiers: "\u{8}")   // Backspace
        input.repeatHeldKey()
        input.hardwareKeyUp(usage: 0x2A)
        input.repeatHeldKey()   // nothing held any more
        #expect(box.messages == [.keyEvent(down: true, key: Keysym.backSpace), .keyEvent(down: true, key: Keysym.backSpace),
                                 .keyEvent(down: false, key: Keysym.backSpace)])
    }

    @Test func stickyCommandGoesWithTheNextKeyOnly() {
        let (input, box) = controller()
        var sticky: [MacModifierFlags] = []
        input.onStickyChange = { sticky.append($0) }
        let command = ModifierProfile.appleRemoteDesktop.command(right: false)
        let c = Keysym.forCharacter("c")!
        let d = Keysym.forCharacter("d")!
        input.accessory(.command)
        #expect(box.messages.isEmpty)   // armed only
        input.typeText("cd")
        #expect(box.messages == [.keyEvent(down: true, key: command), .keyEvent(down: true, key: c),
                                 .keyEvent(down: false, key: c), .keyEvent(down: false, key: command),
                                 .keyEvent(down: true, key: d), .keyEvent(down: false, key: d)])
        #expect(input.stickyModifiers.isEmpty)
        #expect(sticky == [.command, []])
    }

    @Test func stickyModifierGoesWithTheNextClick() {
        let (input, box) = controller()
        let shift = Keysym.shiftL
        input.accessory(.shift)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 40, y: 40), time: 0, geometry: geometry)
        input.touchesEnded(remaining: 0, centroid: CGPoint(x: 40, y: 40), time: 0.1, geometry: geometry)
        #expect(box.messages == [pointer(0, 500, 250), .keyEvent(down: true, key: shift), pointer(1, 500, 250),
                                 pointer(0, 500, 250), .keyEvent(down: false, key: shift)])
    }

    @Test func releasingCommandStopsTheRepeatOfCommandZ() {
        let (input, box) = controller()
        input.hardwareKeyDown(usage: 0xE3, characters: "", charactersIgnoringModifiers: "")
        input.hardwareKeyDown(usage: 0x1D, characters: "z", charactersIgnoringModifiers: "z")
        input.hardwareKeyUp(usage: 0xE3)
        #expect(input.repeatingKey == nil)
        let count = box.messages.count
        input.repeatHeldKey()   // a plain "z" would be typed again
        #expect(box.messages.count == count)
        input.hardwareKeyUp(usage: 0x1D)
    }

    @Test func aSecondFingerInterruptingADirectDragReleasesTheStickyModifier() {
        let (input, box) = controller(.direct)
        input.accessory(.command)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 150, y: 50), time: 0.1, geometry: geometry)
        #expect(input.buttonHeld)
        input.touchesChanged(count: 2, centroid: CGPoint(x: 160, y: 50), time: 0.15, geometry: geometry)
        #expect(!input.buttonHeld)
        #expect(input.stickyModifiers.isEmpty)
        #expect(box.messages.last == .keyEvent(down: false, key: ModifierProfile.appleRemoteDesktop.command(right: false)))
    }

    @Test func aSmallerRemoteScreenBringsThePointerBack() {
        let (input, _) = controller()
        var marker: CGPoint?
        input.onCursorChange = { marker = $0 }
        input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 100), time: 0, geometry: geometry)
        input.touchesChanged(count: 1, centroid: CGPoint(x: 300, y: 200), time: 0.05, geometry: geometry)
        #expect(input.cursor == CGPoint(x: 900, y: 450))
        let smaller = FramebufferGeometry(remoteWidth: 800, remoteHeight: 400,
                                          viewSize: CGSize(width: 500, height: 250), backingScale: 2, mode: .fit)
        input.clampCursor(to: smaller)
        #expect(input.cursor == CGPoint(x: 799, y: 399))
        #expect(marker == CGPoint(x: 799, y: 399))
    }

    @Test func ctrlAltDelOnAPCGoesDownAndUpInOrder() {
        let (input, box) = controller()
        input.profile = .x11
        input.chord(.controlAltDelete)
        #expect(box.messages == [.keyEvent(down: true, key: Keysym.controlL), .keyEvent(down: true, key: Keysym.altL),
                                 .keyEvent(down: true, key: Keysym.delete), .keyEvent(down: false, key: Keysym.delete),
                                 .keyEvent(down: false, key: Keysym.controlL), .keyEvent(down: false, key: Keysym.altL)])
        #expect(input.translator.heldKeysyms.isEmpty)
    }

    @Test func aChordKeepsAHeldModifierAndSpendsAStickyOne() {
        let (input, box) = controller()
        let command = ModifierProfile.appleRemoteDesktop.command(right: false)
        input.hardwareKeyDown(usage: 0xE1, characters: "", charactersIgnoringModifiers: "")   // left shift held
        input.accessory(.control)
        box.messages = []
        input.chord(.f5)
        #expect(box.messages.contains(.keyEvent(down: true, key: Keysym.f(5))))
        #expect(box.messages.last == .keyEvent(down: false, key: Keysym.controlL))
        #expect(!box.messages.contains(.keyEvent(down: false, key: Keysym.shiftL)))   // still held
        #expect(input.stickyModifiers.isEmpty)
        box.messages = []
        input.chord(.forceQuit)
        #expect(box.messages.contains(.keyEvent(down: true, key: command)))
        #expect(box.messages.contains(.keyEvent(down: false, key: command)))
        input.releaseAll()
        #expect(input.translator.heldKeysyms.isEmpty)
    }

    @Test func theKeysMenuOffersEachKindItsOwnChords() {
        #expect(ScreenKeyChord.systemChords(for: .x11) == [.controlAltDelete])
        #expect(ScreenKeyChord.systemChords(for: .appleRemoteDesktop) == [.forceQuit, .appSwitcher, .spotlight])
        #expect(ScreenKeyChord.functionKeys.map(\.literalTitle) == (1...12).map { "F\($0)" })
    }

    // MARK: iPad pointer

    @Test func thePointerMovesTheRemotePointerWhereItIsInEitherMode() {
        for mode in [TouchInputController.Mode.trackpad, .direct] {
            let (input, box) = controller(mode)
            input.pointerMoved(to: CGPoint(x: 100, y: 50), geometry: geometry)
            input.pointerMoved(to: CGPoint(x: 600, y: -10), geometry: geometry)   // outside: clamped
            #expect(box.messages == [pointer(0, 200, 100), pointer(0, 999, 0)])
        }
    }

    @Test func aPointerClickAndDragAndARightClick() {
        let (input, box) = controller()
        input.accessory(.command)
        input.pointerButton(.left, down: true, at: CGPoint(x: 100, y: 50), geometry: geometry)
        input.pointerMoved(to: CGPoint(x: 150, y: 50), geometry: geometry)
        input.pointerButton(.left, down: false, at: CGPoint(x: 150, y: 50), geometry: geometry)
        #expect(!input.buttonHeld)
        #expect(input.stickyModifiers.isEmpty)
        #expect(box.messages.contains(pointer(1, 300, 100)))
        #expect(box.messages.contains(pointer(0, 300, 100)))
        box.messages = []
        input.pointerButton(.right, down: true, at: CGPoint(x: 10, y: 10), geometry: geometry)
        input.pointerButton(.right, down: false, at: CGPoint(x: 10, y: 10), geometry: geometry)
        #expect(box.messages.first == pointer(0, 20, 20))
        #expect(!input.buttonHeld)
    }

    @Test func pointerScrollGoesUnderThePointerAndReleaseAllLetsGoOfAHeldButton() {
        let (input, box) = controller()
        input.pointerScrolled(by: CGVector(dx: 0, dy: 60), at: CGPoint(x: 100, y: 50), began: true, geometry: geometry)
        // Under the pointer, then one wheel step toward the top (as two fingers dragged down 60 points).
        #expect(box.messages == [pointer(0, 200, 100), pointer(8, 200, 100), pointer(0, 200, 100)])
        input.pointerButton(.left, down: true, at: CGPoint(x: 100, y: 50), geometry: geometry)
        #expect(input.buttonHeld)
        input.releaseAll()
        #expect(!input.buttonHeld)
    }

    @Test func softwareKeyboardReturnBackspaceAndRowKeys() {
        let (input, box) = controller()
        input.typeText("\n")
        input.deleteBackward()
        input.accessory(.escape)
        input.accessory(.left)
        #expect(box.messages == [.keyEvent(down: true, key: Keysym.return), .keyEvent(down: false, key: Keysym.return),
                                 .keyEvent(down: true, key: Keysym.backSpace), .keyEvent(down: false, key: Keysym.backSpace),
                                 .keyEvent(down: true, key: Keysym.escape), .keyEvent(down: false, key: Keysym.escape),
                                 .keyEvent(down: true, key: Keysym.left), .keyEvent(down: false, key: Keysym.left)])
    }

    @Test func x11ProfileSendsCommandAsSuper() {
        let (input, box) = controller()
        input.profile = .x11
        input.hardwareKeyDown(usage: 0xE3, characters: "", charactersIgnoringModifiers: "")
        #expect(box.messages == [.keyEvent(down: true, key: Keysym.superL)])
    }
}

private final class Box {
    var messages: [ClientMessage] = []
    var pans: [CGVector] = []
}

/// Pinch zoom and panning (`FramebufferZoom`) and the shared geometry's zoom factor.
struct FramebufferZoomTests {
    private let fit = FramebufferGeometry(remoteWidth: 1000, remoteHeight: 500,
                                          viewSize: CGSize(width: 500, height: 250), backingScale: 2, mode: .fit)

    @Test func zoomOneIsTheModesOwnScale() {
        #expect(fit.scale == 0.5)
        #expect(fit.zoom == 1)
        let doubled = FramebufferZoom.rezoomed(fit, zoom: 2, scrollOffset: .zero)
        #expect(doubled.scale == 1)
        #expect(doubled.contentRect.size == CGSize(width: 1000, height: 500))
    }

    @Test func pinchKeepsTheRemotePointUnderTheFingers() {
        let anchor = CGPoint(x: 300, y: 100)
        let remote = fit.remotePoint(forViewPoint: anchor)
        let offset = FramebufferZoom.offset(zoomingTo: 3, around: anchor, from: fit)
        let zoomed = FramebufferZoom.rezoomed(fit, zoom: 3, scrollOffset: offset)
        let back = zoomed.viewPoint(forRemotePoint: remote)
        #expect(abs(back.x - anchor.x) <= 0.5)
        #expect(abs(back.y - anchor.y) <= 0.5)
    }

    @Test func zoomIsLimitedAndTheOffsetStaysWithinTheContent() {
        let offset = FramebufferZoom.offset(zoomingTo: 50, around: CGPoint(x: 499, y: 249), from: fit)
        let zoomed = FramebufferZoom.rezoomed(fit, zoom: FramebufferZoom.range.upperBound, scrollOffset: offset)
        #expect(offset.x <= zoomed.contentRect.width - 500)
        #expect(offset.y <= zoomed.contentRect.height - 250)
        #expect(FramebufferZoom.offset(zoomingTo: 0.2, around: .zero, from: fit) == .zero)
    }

    @Test func panFollowsTheFingersAndStopsAtTheEdges() {
        let zoomed = FramebufferZoom.rezoomed(fit, zoom: 2, scrollOffset: CGPoint(x: 100, y: 100))
        #expect(FramebufferZoom.offset(panning: CGVector(dx: -40, dy: 20), from: CGPoint(x: 100, y: 100), in: zoomed)
                    == CGPoint(x: 140, y: 80))
        #expect(FramebufferZoom.offset(panning: CGVector(dx: 1000, dy: -1000), from: CGPoint(x: 100, y: 100), in: zoomed)
                    == CGPoint(x: 0, y: 250))
    }

    @Test func thePointerPullsTheScreenAlongAtAnEdge() {
        let zoomed = FramebufferZoom.rezoomed(fit, zoom: 2, scrollOffset: CGPoint(x: 100, y: 100))
        let inside = FramebufferZoom.offset(revealing: CGPoint(x: 250, y: 125), margin: 24,
                                            from: CGPoint(x: 100, y: 100), in: zoomed)
        #expect(inside == CGPoint(x: 100, y: 100))
        let right = FramebufferZoom.offset(revealing: CGPoint(x: 490, y: 125), margin: 24,
                                           from: CGPoint(x: 100, y: 100), in: zoomed)
        #expect(right == CGPoint(x: 114, y: 100))
    }
}

/// The view itself: drawing, and nothing held once the app stops being active or the screen goes.
@MainActor
struct FramebufferUIViewTests {
    @Test func resigningActiveAndTearingDownReleaseEverything() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try FramebufferRenderer(device: device)
        renderer.resize(width: 1000, height: 500)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 500, height: 250))
        let view = FramebufferUIView(frame: window.bounds)
        var messages: [ClientMessage] = []
        view.input.onInput = { messages += $0 }
        view.renderer = renderer
        window.addSubview(view)
        window.makeKeyAndVisible()
        view.layoutIfNeeded()
        let geometry = try #require(view.geometry)
        #expect(geometry.scale == 0.5)

        view.input.hardwareKeyDown(usage: 0xE1, characters: "", charactersIgnoringModifiers: "")   // ⇧
        view.input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0, geometry: geometry)
        view.input.touchesEnded(remaining: 0, centroid: CGPoint(x: 100, y: 50), time: 0.1, geometry: geometry)
        view.input.touchesChanged(count: 1, centroid: CGPoint(x: 100, y: 50), time: 0.2, geometry: geometry)
        #expect(view.input.buttonHeld)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect(!view.input.buttonHeld)
        #expect(view.input.translator.heldKeysyms.isEmpty)
        #expect(messages.contains(.keyEvent(down: false, key: Keysym.shiftL)))

        view.input.hardwareKeyDown(usage: 0x04, characters: "a", charactersIgnoringModifiers: "a")
        view.tearDownInput()
        #expect(view.input.translator.heldKeysyms.isEmpty)
        #expect(messages.last == .keyEvent(down: false, key: Keysym.forCharacter("a")!))
    }

    @Test func softwareKeyboardIsDownUntilAskedFor() {
        let view = FramebufferUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(view.inputView != nil)            // an empty input view: no software keyboard
        #expect(view.inputAccessoryView == nil)
        view.showsSoftwareKeyboard = true
        #expect(view.inputView == nil)
        #expect(view.inputAccessoryView is ScreenAccessoryBar)
    }

    /// Tabletop: the keyboard has no accessory (iOS would put it in the fold); the layout's row follows the
    /// sticky modifiers like the keyboard's.
    @Test func tabletopMovesTheKeyRowOffTheKeyboard() {
        let view = FramebufferUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        view.showsSoftwareKeyboard = true
        view.usesInlineAccessory = true
        #expect(view.inputAccessoryView == nil)
        view.input.accessory(.command)
        #expect(view.inlineAccessoryBar.sticky == .command)
        view.inlineAccessoryBar.hidesKeyboardButton?.sendActions(for: .primaryActionTriggered)
        #expect(!view.showsSoftwareKeyboard)
        view.showsSoftwareKeyboard = true
        view.usesInlineAccessory = false
        #expect(view.inputAccessoryView is ScreenAccessoryBar)
    }
}
