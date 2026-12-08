import CoreGraphics
import Observation

/// A hinge's status as UIKit reports it (`UIHinge.Status`, iOS 27.1), without UIKit.
enum HingeStatus: Equatable {
    case unknown, closed, partiallyOpen, fullyOpen
}

/// One hinge reading: its status and, when known, its angle in radians.
struct HingeReading: Equatable {
    var status: HingeStatus
    var angle: Double?
}

/// The iPhone Duo's posture for a window (Design › Foldable layout). Pure, so the rule is tested without UIKit.
/// The rule and its numbers come from Tether, where they were measured on the device (2026-12-03 and 12-07).
enum FoldPosture: Equatable {
    /// Every device but a half-open Duo: the usual layout.
    case normal
    /// Half open, held laptop-style: the session above the hinge, the keyboard and its key row below it.
    case tabletop
    /// Folded into an A on the outer display, landscape: the session alone, to watch, no keyboard and no bars.
    case tent

    /// A partially open hinge counts as tabletop between these angles (radians, 15° to 165°): outside them
    /// the device is practically closed or flat, whatever the status says.
    static let tabletopAngles: ClosedRange<Double> = 0.26...2.88

    /// A hinge folded this far onto the outer display enters the tent (radians, 20° to 110°). Measured on the
    /// iPhone Duo: tent reads `closed` at 33.6° (Tether, 2026-12-03) and 51.9° (RemoteDeck probe, 2026-12-08),
    /// folded flat `closed` at 0°.
    static let tentAngles: ClosedRange<Double> = 0.35...1.92
    /// Once in the tent, it holds over this wider range (12° to 125°), so a reading jittering at an edge does not
    /// toggle it.
    static let tentHoldAngles: ClosedRange<Double> = 0.21...2.18

    /// The fold runs horizontally when the screen is portrait-shaped: the Duo's inner display (669×951 pt) is
    /// two outer displays stacked, so the fold halves its long side. The screen, not the window, decides.
    static func foldIsHorizontal(screen: CGSize) -> Bool { screen.height > screen.width }

    /// - Tabletop: the inner display (regular width), partially open within `tabletopAngles` (a status without
    ///   an angle counts as half open), fold across the window.
    /// - Tent: the outer display (compact width) in landscape, the hinge `closed` within `tentAngles`
    ///   (`tentHoldAngles` when `wasTent`). Unfolding reads `partiallyOpen`, so it never counts.
    /// No hinge (any other device, iOS before 27.1), unknown, closed flat or fully open: normal.
    static func posture(hinge: HingeReading?, regularWidth: Bool, screen: CGSize, wasTent: Bool = false) -> FoldPosture {
        guard let hinge else { return .normal }
        if hinge.status == .partiallyOpen, regularWidth, foldIsHorizontal(screen: screen),
           tabletopAngles.contains(hinge.angle ?? .pi / 2) {
            return .tabletop
        }
        if hinge.status == .closed, !regularWidth, screen.width > screen.height, let angle = hinge.angle,
           (wasTent ? tentHoldAngles : tentAngles).contains(angle) {
            return .tent
        }
        return .normal
    }
}

/// Holds a screen's posture while the hinge moves: every change applies at once, except entering the tent, which
/// waits until the reading has held for `tentSettle`. Unfolding passes through the tent angles on the outer
/// display; a brief pass must not flash the tent layout (Tether's `SettledWindowLayout`).
@MainActor @Observable
final class SettledPosture {
    private(set) var posture: FoldPosture = .normal
    @ObservationIgnored private var isSet = false
    @ObservationIgnored private let tentSettle: Duration
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(tentSettle: Duration = .milliseconds(500)) {
        self.tentSettle = tentSettle
    }

    /// The first proposal applies at once (a screen opens in its posture, tent included).
    func propose(_ next: FoldPosture) {
        pending?.cancel()
        pending = nil
        guard isSet else {
            isSet = true
            posture = next
            return
        }
        guard next != posture else { return }
        guard next == .tent else {
            posture = next
            return
        }
        let delay = tentSettle
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.posture = next
        }
    }
}

/// Where things go in the tabletop posture, in the coordinates of a view laid out below the top safe area.
/// On the device the declared keyboard frame starts above the hinge (456 of 951 pt) but is transparent down to
/// its keys (555 pt, 80 pt below the hinge): iOS would put an input accessory view above that frame, in the
/// fold. So the key row is drawn by the layout, its bottom edge on the keys.
struct TabletopGeometry: Equatable {
    /// Points kept clear on each side of the fold.
    static let foldClearance: CGFloat = 12
    /// Where the keys start below the hinge with the keyboard up (measured on the iPhone Duo, iOS 27.3).
    static let keysBelowHinge: CGFloat = 80
    /// A bottom safe-area inset above this is the software keyboard, not the home indicator.
    static let keyboardInsetThreshold: CGFloat = 120

    /// The hinge, at the middle of the whole window.
    let fold: CGFloat
    /// The session's height: it stops above the fold (and above the keyboard frame when that is higher).
    let sessionHeight: CGFloat
    let keyboardUp: Bool

    /// `height`: the view's height; `topInset`/`bottomInset`: its safe-area insets (the keyboard included).
    init(height: CGFloat, topInset: CGFloat, bottomInset: CGFloat) {
        fold = (height + topInset + bottomInset) / 2 - topInset
        sessionHeight = max(0, min(fold - Self.foldClearance, height))
        keyboardUp = bottomInset > Self.keyboardInsetThreshold
    }

    /// The key row's top: its bottom edge on the keys.
    func barTop(barHeight: CGFloat) -> CGFloat { fold + Self.keysBelowHinge - barHeight }
}
