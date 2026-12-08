import AppKit

/// The app lifecycle events the shared models observe (T10.2, design 2026-12-07 › Decoupling):
/// AppKit's on macOS. The iOS app declares the same members over UIKit and its scene phase, where
/// "sleep" and "wake" are the app leaving and coming back to the foreground.
enum PlatformLifecycle {
    static let willTerminate = NSApplication.willTerminateNotification
    static let didBecomeActive = NSApplication.didBecomeActiveNotification
    static let willSleep = NSWorkspace.willSleepNotification
    static let didWake = NSWorkspace.didWakeNotification
    /// The center `willSleep` / `didWake` are posted on.
    @MainActor static var systemCenter: NotificationCenter { NSWorkspace.shared.notificationCenter }
    /// Brings the app forward (a click on a Status Notification).
    @MainActor static func activateApp() { NSApplication.shared.activate() }
}

/// Local Network privacy (T10.6b). The Local Network pane has no documented anchor: the button opens
/// Privacy & Security and the banner names the pane.
enum LocalNetworkSettings {
    static let url = URL(string: "x-apple.systempreferences:com.apple.preference.security")!
    static let messageKey = "session_local_network_denied_mac"
    static let buttonKey = "discovery_open_settings"
}

/// The platform's view class, for the seams that hand a view to SwiftUI (`TerminalSurface.view`).
typealias PlatformView = NSView
