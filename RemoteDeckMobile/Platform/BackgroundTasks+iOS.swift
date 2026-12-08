import UIKit

/// `UIApplication`'s background tasks (T10.6): the few seconds the sessions need to close cleanly after
/// the app leaves the foreground (`ForegroundLifecycle`).
@MainActor
final class ApplicationBackgroundTasks: BackgroundTaskRunning {
    func begin(onExpiry: @escaping @MainActor () -> Void) -> Int? {
        let id = UIApplication.shared.beginBackgroundTask(withName: "Close sessions") {
            MainActor.assumeIsolated { onExpiry() }
        }
        return id == .invalid ? nil : id.rawValue
    }

    func end(_ id: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: id))
    }
}
