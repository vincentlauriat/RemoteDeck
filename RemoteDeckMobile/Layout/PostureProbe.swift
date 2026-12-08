#if DEBUG
import CoreMotion
import SwiftUI
import UIKit

/// Debug-only posture probe (the tabletop key-row bug, 2026-12-08; the same tool found Tether's): shows on the
/// terminal screen what the layout sees (hinge, window, insets, screen, size classes, gravity, the keyboard frame
/// iOS declares, the posture and the tabletop geometry it chose, where the key row and the terminal really are)
/// and records it, labelled, to Documents/posture-probe.jsonl, which a Mac pulls off the device with
/// `xcrun devicectl device copy from --domain-type appDataContainer --domain-identifier fr.vincentlauriat.remotedeck.dev
/// --source Documents/posture-probe.jsonl --destination …`.
///
/// Shown in a Debug build until Hide; `-RemoteDeckPostureProbe YES` brings it back (and shows it in a demo mode
/// too). Otherwise never in a `-LibraryDemo` mode (screenshots) nor under XCTest.
@MainActor @Observable
final class PostureProbe {
    static let shared = PostureProbe()
    private(set) var gravity: (x: Double, y: Double, z: Double)?
    /// The keyboard's end frame from the last `keyboardWillChangeFrame`, in screen coordinates.
    private(set) var keyboardFrame: CGRect?
    private(set) var recorded = 0
    var visible: Bool {
        didSet {
            UserDefaults.standard.set(!visible, forKey: Self.hiddenKey)
            if visible { start() } else { stop() }
        }
    }
    private static let hiddenKey = "RemoteDeckPostureProbeHidden"
    private static let argumentKey = "RemoteDeckPostureProbe"
    private let motion = CMMotionManager()
    private var observer: (any NSObjectProtocol)?

    private init() {
        let defaults = UserDefaults.standard
        let asked = defaults.volatileDomain(forName: UserDefaults.argumentDomain)[Self.argumentKey] != nil
        if asked { defaults.set(!defaults.bool(forKey: Self.argumentKey), forKey: Self.hiddenKey) }
        // Asked for on the command line: shown even in a demo mode (to check the probe itself).
        let quiet = !asked && (LibraryDemo.isEnabled || LibraryStore.isRunningTests())
        visible = !quiet && !defaults.bool(forKey: Self.hiddenKey)
        observer = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated { self?.keyboardFrame = frame }
        }
        if visible { start() }
    }

    private func start() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.2
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let g = data?.gravity else { return }
            MainActor.assumeIsolated { self?.gravity = (g.x, g.y, g.z) }
        }
    }

    private func stop() {
        motion.stopDeviceMotionUpdates()
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    static var fileURL: URL { URL.documentsDirectory.appending(path: "posture-probe.jsonl") }

    func record(_ label: String, _ snapshot: [String: String]) {
        var line = snapshot
        line["label"] = label
        line["time"] = ISO8601DateFormatter().string(from: .now)
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        let entry = data + Data("\n".utf8)
        if let handle = try? FileHandle(forWritingTo: Self.fileURL) {
            handle.seekToEndOfFile()
            handle.write(entry)
            try? handle.close()
        } else {
            try? entry.write(to: Self.fileURL)
        }
        recorded += 1
    }
}

/// The probe's panel, over the top of the terminal screen. Only its buttons take touches.
struct PostureProbeOverlay: View {
    let window: CGSize
    let insets: EdgeInsets
    let hinge: HingeReading?
    let screen: CGSize
    let posture: FoldPosture
    let geometry: TabletopGeometry
    let terminalView: TerminalView?
    @Environment(\.horizontalSizeClass) private var hClass
    @Environment(\.verticalSizeClass) private var vClass
    @State private var probe = PostureProbe.shared

    private static let labels = ["folded", "half-open", "half-open-kbd", "open", "tent"]

    var body: some View {
        if probe.visible, hinge != nil || screen != .zero {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines, id: \.self) { Text($0).allowsHitTesting(false) }
                HStack(spacing: 4) {
                    ForEach(Self.labels, id: \.self) { label in
                        Button(label) { probe.record(label, snapshot) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                }
                HStack {
                    Text("recorded: \(probe.recorded)").allowsHitTesting(false)
                    Spacer()
                    Button("Hide") { probe.visible = false }.controlSize(.mini)
                }
            }
            .font(.system(size: 9, design: .monospaced))
            .padding(6)
            .background(.black.opacity(0.75), in: .rect(cornerRadius: 8))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var lines: [String] {
        let s = snapshot
        return [
            "hinge \(s["hinge"]!) \(s["angleDeg"]!)° posture \(s["posture"]!)",
            "window \(s["window"]!) insets \(s["insets"]!)",
            "screen \(s["screen"]!) h=\(s["hClass"]!) v=\(s["vClass"]!) \(s["interfaceOrientation"]!)",
            "kbd \(s["keyboardFrame"]!) up=\(s["keyboardUp"]!)",
            "fold \(s["fold"]!) barTop \(s["barTop"]!) session \(s["sessionHeight"]!)",
            "row \(s["rowFrame"]!) accessory \(s["accessory"]!)",
            "term \(s["terminalFrame"]!) gravity \(s["gravity"]!)",
        ]
    }

    /// Every frame in screen points, so the keyboard, the row and the hinge compare directly.
    private var snapshot: [String: String] {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        func size(_ s: CGSize) -> String { "\(Int(s.width))x\(Int(s.height))" }
        func rect(_ r: CGRect?) -> String {
            guard let r, !r.isNull else { return "-" }
            return "y\(Int(r.minY))-\(Int(r.maxY)) x\(Int(r.minX)) w\(Int(r.width))"
        }
        func onScreen(_ view: UIView?) -> CGRect? {
            guard let view, let window = view.window else { return nil }
            return window.convert(view.convert(view.bounds, to: window), to: window.screen.coordinateSpace)
        }
        let angle = hinge?.angle.map { String(format: "%.1f", $0 * 180 / .pi) } ?? "-"
        let g = probe.gravity.map { String(format: "%.2f,%.2f,%.2f", $0.x, $0.y, $0.z) } ?? "-"
        let bar = terminalView?.inlineAccessoryBar
        let accessory: String = switch (terminalView?.usesInlineAccessory, terminalView?.inputAccessoryView != nil) {
        case (true?, _): "inline"
        case (false?, true): "keyboard"
        default: "none"
        }
        return [
            "hinge": hinge.map { "\($0.status)" } ?? "none",
            "angleDeg": angle,
            "posture": "\(posture)",
            "window": size(window),
            "insets": String(format: "t%.0f l%.0f b%.0f r%.0f", insets.top, insets.leading, insets.bottom, insets.trailing),
            "screen": size(screen),
            "hClass": hClass.map { "\($0)" } ?? "-",
            "vClass": vClass.map { "\($0)" } ?? "-",
            "interfaceOrientation": scene.map { "\($0.effectiveGeometry.interfaceOrientation.rawValue)" } ?? "-",
            "keyboardFrame": rect(probe.keyboardFrame),
            "keyboardUp": "\(geometry.keyboardUp)",
            "fold": String(format: "%.1f+t%.0f", geometry.fold, insets.top),
            "barTop": String(format: "%.1f", geometry.barTop(barHeight: TerminalAccessoryBar.height)),
            "sessionHeight": String(format: "%.1f", geometry.sessionHeight),
            "rowFrame": rect(onScreen(bar)),
            "accessory": accessory,
            "terminalFrame": rect(onScreen(terminalView)),
            "gravity": g,
        ]
    }
}
#endif
