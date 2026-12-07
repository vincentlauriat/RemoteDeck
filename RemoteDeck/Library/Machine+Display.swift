import Foundation
import RemoteDeckCore

// Display helpers of the library rows and the Connect controls, shared by the macOS and iOS
// views (T10.2).

extension MachineKind {
    /// SF Symbol per kind (DesignBrief › Sidebar rows).
    var symbolName: String {
        switch self {
        case .macARD: "desktopcomputer"
        case .vnc: "display"
        case .anthropicVM: "sparkles"
        case .ssh: "terminal"
        }
    }

    var titleKey: String { "kind_\(rawValue)" }

    /// The kinds the Machine Editor offers, in picker order.
    static var editorKinds: [MachineKind] { allCases }
}

extension Machine {
    /// AppFlow › Connect validation, shared by every Connect control: a host and a port 1–65535.
    var canConnect: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(port)
    }

    /// `host:port`, with IPv6 literals in brackets (`[fe80::1%en0]:5901`). With
    /// `omittingDefaultPort`, port 5900 is left out (sidebar rows).
    func displayAddress(omittingDefaultPort: Bool = false) -> String {
        if omittingDefaultPort && port == 5900 { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}
