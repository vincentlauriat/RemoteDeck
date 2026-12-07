import UIKit

/// The iOS side of `PlatformLifecycle` (T10.2). iOS has no system sleep notification for an app: the
/// app posts `willSleep` when its last scene leaves the foreground and `didWake` when one comes back
/// (T10.6), so sessions take the suspend / resume path the Mac takes around sleep.
enum PlatformLifecycle {
    static let willTerminate = UIApplication.willTerminateNotification
    static let didBecomeActive = UIApplication.didBecomeActiveNotification
    static let willSleep = Notification.Name("fr.vincentlauriat.remotedeck.appWillSuspend")
    static let didWake = Notification.Name("fr.vincentlauriat.remotedeck.appDidResume")
    @MainActor static var systemCenter: NotificationCenter { .default }
    /// A notification tap already brings the app forward on iOS.
    @MainActor static func activateApp() {}
}

/// The platform's view class, for the seams that hand a view to SwiftUI (`TerminalSurface.view`).
typealias PlatformView = UIView
