import SwiftUI
import UIKit

/// Reads the device's hinge (Design › Foldable layout): an invisible view carrying a `UIHingeInteraction`
/// (iOS 27.1). The handler gets the current hinge at once and on every change, and `nil` when the view is in a
/// hierarchy without a hinge (every device but a foldable). Before iOS 27.1 nothing is added. The same view
/// reports the size of its screen (bounds follow the orientation): the fold's axis comes from the screen.
struct HingeObserver: UIViewRepresentable {
    let onChange: @MainActor (HingeReading?) -> Void
    let onScreen: @MainActor (CGSize) -> Void

    func makeUIView(context: Context) -> ScreenReportingView {
        let view = ScreenReportingView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onScreen = onScreen
        if #available(iOS 27.1, *) {
            let report = onChange
            view.addInteraction(UIHingeInteraction { _, update in
                report(update.hinge.map(Self.reading))
            })
        }
        return view
    }

    func updateUIView(_ view: ScreenReportingView, context: Context) {}

    @available(iOS 27.1, *)
    private static func reading(_ hinge: UIHinge) -> HingeReading {
        let status: HingeStatus = switch hinge.status {
        case .closed: .closed
        case .partiallyOpen: .partiallyOpen
        case .fullyOpen: .fullyOpen
        default: .unknown
        }
        return HingeReading(status: status, angle: Double(hinge.angle))
    }
}

/// Laid out again on every rotation, fold and display switch; reports its screen's size when it changes.
final class ScreenReportingView: UIView {
    var onScreen: (@MainActor (CGSize) -> Void)?
    private var reported: CGSize?

    override func layoutSubviews() {
        super.layoutSubviews()
        report()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        report()
    }

    private func report() {
        guard let size = window?.windowScene?.screen.bounds.size, size != reported else { return }
        reported = size
        onScreen?(size)
    }
}
