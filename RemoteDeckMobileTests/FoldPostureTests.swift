import Testing
import UIKit
@testable import RemoteDeckMobile

/// The iPhone Duo's tabletop posture (Design › Foldable layout). The numbers are those measured on the device
/// for Tether (iOS 27.3, 2026-12-07): inner display 669×951 pt, keyboard frame declared from 456 pt, keys from
/// 555 pt, hinge at 475.5 pt.
@MainActor
struct FoldPostureTests {
    private let inner = CGSize(width: 669, height: 951)

    @Test func halfOpenInnerDisplayIsTabletop() {
        let half = HingeReading(status: .partiallyOpen, angle: 1.6)
        #expect(FoldPosture.posture(hinge: half, regularWidth: true, screen: inner) == .tabletop)
        // A status without an angle counts as half open.
        #expect(FoldPosture.posture(hinge: HingeReading(status: .partiallyOpen), regularWidth: true, screen: inner) == .tabletop)
    }

    @Test func everythingElseIsNormal() {
        let half = HingeReading(status: .partiallyOpen, angle: 1.6)
        #expect(FoldPosture.posture(hinge: nil, regularWidth: true, screen: inner) == .normal)   // no hinge
        #expect(FoldPosture.posture(hinge: half, regularWidth: false, screen: inner) == .normal) // outer display
        #expect(FoldPosture.posture(hinge: half, regularWidth: true,
                                    screen: CGSize(width: 951, height: 669)) == .normal)          // held like a book
        #expect(FoldPosture.posture(hinge: HingeReading(status: .fullyOpen, angle: 3.14),
                                    regularWidth: true, screen: inner) == .normal)
        #expect(FoldPosture.posture(hinge: HingeReading(status: .closed, angle: 0),
                                    regularWidth: true, screen: inner) == .normal)
        // Partially open but practically flat or closed.
        #expect(FoldPosture.posture(hinge: HingeReading(status: .partiallyOpen, angle: 3.0),
                                    regularWidth: true, screen: inner) == .normal)
        #expect(FoldPosture.posture(hinge: HingeReading(status: .partiallyOpen, angle: 0.1),
                                    regularWidth: true, screen: inner) == .normal)
    }

    /// Tent: the outer display (compact) in landscape, folded into an A. Probe sample on the Duo (2026-12-08):
    /// `closed` at 51.9°, screen 678×466.
    @Test func foldedIntoAnAOnTheOuterDisplayIsTent() {
        let outer = CGSize(width: 678, height: 466)
        let tent = HingeReading(status: .closed, angle: 51.9 * .pi / 180)
        #expect(FoldPosture.posture(hinge: tent, regularWidth: false, screen: outer) == .tent)
        // Folded flat, portrait, the inner display, or a hinge without an angle: not a tent.
        #expect(FoldPosture.posture(hinge: HingeReading(status: .closed, angle: 0),
                                    regularWidth: false, screen: outer) == .normal)
        #expect(FoldPosture.posture(hinge: tent, regularWidth: false,
                                    screen: CGSize(width: 466, height: 678)) == .normal)
        #expect(FoldPosture.posture(hinge: tent, regularWidth: true, screen: outer) == .normal)
        #expect(FoldPosture.posture(hinge: HingeReading(status: .closed), regularWidth: false, screen: outer) == .normal)
        // Unfolding reads partiallyOpen at the same angles: never a tent.
        #expect(FoldPosture.posture(hinge: HingeReading(status: .partiallyOpen, angle: 0.9),
                                    regularWidth: false, screen: outer) == .normal)
    }

    /// Once in the tent, a reading at the edge (115°) keeps it; it would not enter it.
    @Test func tentHoldsOverAWiderRange() {
        let outer = CGSize(width: 678, height: 466)
        let edge = HingeReading(status: .closed, angle: 115 * .pi / 180)
        #expect(FoldPosture.posture(hinge: edge, regularWidth: false, screen: outer) == .normal)
        #expect(FoldPosture.posture(hinge: edge, regularWidth: false, screen: outer, wasTent: true) == .tent)
    }

    /// Entering the tent waits for the reading to hold; every other change applies at once.
    @Test func enteringTheTentWaitsLeavingDoesNot() async throws {
        let settled = SettledPosture(tentSettle: .milliseconds(100))
        settled.propose(.normal)
        settled.propose(.tent)
        #expect(settled.posture == .normal)
        // A brief pass (unfolding) is cancelled by the next reading.
        settled.propose(.normal)
        try await Task.sleep(for: .milliseconds(250))
        #expect(settled.posture == .normal)
        settled.propose(.tent)
        try await Task.sleep(for: .milliseconds(250))
        #expect(settled.posture == .tent)
        settled.propose(.tabletop)
        #expect(settled.posture == .tabletop)
        // The first proposal applies at once, tent included.
        let opened = SettledPosture(tentSettle: .seconds(10))
        opened.propose(.tent)
        #expect(opened.posture == .tent)
    }

    /// The bug Vincent saw: the key row in the fold. Its bottom edge must be on the keys (555 pt).
    @Test func keyRowSitsOnTheKeysNotInTheFold() {
        let top: CGFloat = 59
        let bottom = 951 - 456   // the declared keyboard frame
        let geometry = TabletopGeometry(height: 951 - top - CGFloat(bottom), topInset: top, bottomInset: CGFloat(bottom))
        #expect(geometry.keyboardUp)
        #expect(geometry.fold + top == 475.5)
        let barTop = geometry.barTop(barHeight: TerminalAccessoryBar.height) + top
        #expect(barTop + TerminalAccessoryBar.height == 555.5)
        #expect(barTop > 475.5)                        // below the hinge
        // The session stays above the keyboard frame and the fold.
        #expect(geometry.sessionHeight + top <= 456)
    }

    @Test func keyboardDownLeavesTheSessionAboveTheFold() {
        let geometry = TabletopGeometry(height: 951 - 59 - 34, topInset: 59, bottomInset: 34)
        #expect(!geometry.keyboardUp)                  // the home indicator only
        #expect(geometry.sessionHeight == geometry.fold - TabletopGeometry.foldClearance)
    }

    /// In tabletop the keyboard gets no accessory; the inline row shares Ctrl with it.
    @Test func inlineRowReplacesTheKeyboardAccessory() throws {
        let surface = GhosttyTerminalSurface()
        let view = try #require(surface.view as? TerminalView)
        #expect(view.inputAccessoryView is TerminalAccessoryBar)
        view.usesInlineAccessory = true
        #expect(view.inputAccessoryView == nil)
        view.accessoryTapped(.control)
        #expect(view.inlineAccessoryBar.controlArmed)
        view.usesInlineAccessory = false
        #expect(view.inputAccessoryView is TerminalAccessoryBar)
        #expect((view.inputAccessoryView as? TerminalAccessoryBar)?.controlArmed == true)
    }
}
