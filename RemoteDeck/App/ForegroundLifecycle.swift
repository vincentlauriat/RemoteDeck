import Foundation

/// Asks the system for a little time to finish work after the app leaves the foreground
/// (`UIApplication.beginBackgroundTask` on iOS; a fake in the tests).
@MainActor
protocol BackgroundTaskRunning: AnyObject {
    /// Starts a grace period; `onExpiry` runs if the system ends it before `end`. Nil when refused.
    func begin(onExpiry: @escaping @MainActor () -> Void) -> Int?
    func end(_ id: Int)
}

/// The iOS app's foreground and background (T10.6, design 2026-12-07 › Lifecycle and network).
///
/// iOS suspends an app a few seconds after it leaves the foreground and rarely sends `willTerminate`
/// to a suspended one. So leaving the foreground takes the Mac's sleep path: `willSleep` is posted on
/// `PlatformLifecycle.systemCenter`, `SessionManager` closes every session cleanly (input released,
/// records ended, sockets closed) and `ReachabilityMonitor` stops probing; a background task keeps the
/// app awake until those teardowns are over. Coming back posts `didWake`: one automatic reconnect per
/// session (`SessionResilience`), probes again after the grace.
///
/// Status dots are foreground-only and start at the first `.active` once onboarding is done (probes
/// open sockets, which may raise the Local Network prompt): `reachabilityAllowed`.
@MainActor
final class ForegroundLifecycle {
    enum Phase: Equatable, Sendable { case active, inactive, background }

    /// Sessions are closed for the background and wait for `.active`.
    private(set) var isSuspended = false
    private(set) var startedReachability = false
    /// The running background task, if any.
    private(set) var backgroundTask: Int?

    private let center: NotificationCenter
    private let backgroundTasks: any BackgroundTaskRunning
    private let suspensionsFinished: @MainActor () async -> Void
    private let startReachability: @MainActor () -> Void
    private let reachabilityAllowed: @MainActor () -> Bool
    private var isActive = false

    init(center: NotificationCenter, backgroundTasks: any BackgroundTaskRunning,
         suspensionsFinished: @escaping @MainActor () async -> Void,
         startReachability: @escaping @MainActor () -> Void,
         reachabilityAllowed: @escaping @MainActor () -> Bool) {
        self.center = center
        self.backgroundTasks = backgroundTasks
        self.suspensionsFinished = suspensionsFinished
        self.startReachability = startReachability
        self.reachabilityAllowed = reachabilityAllowed
    }

    /// The app's (not one scene's) phase: `.background` only once every scene left the foreground.
    /// `.inactive` (Control Center, the app switcher, a call banner) changes nothing.
    func phaseChanged(_ phase: Phase) {
        switch phase {
        case .background: enterBackground()
        case .active: becomeActive()
        case .inactive: break
        }
    }

    /// Onboarding just ended: the dots may start if the app is in the foreground.
    func reachabilityMayStart() {
        if isActive { startReachabilityIfAllowed() }
    }

    private func enterBackground() {
        isActive = false
        guard !isSuspended else { return }
        isSuspended = true
        // A previous grace still running belongs to an older teardown: this one covers it too.
        if let previous = backgroundTask { backgroundTasks.end(previous) }
        let id = backgroundTasks.begin { [weak self] in self?.endBackgroundTask(nil) }
        backgroundTask = id
        center.post(name: PlatformLifecycle.willSleep, object: nil)
        let finished = suspensionsFinished
        Task { [weak self] in
            await finished()
            self?.endBackgroundTask(id)
        }
    }

    private func becomeActive() {
        isActive = true
        if isSuspended {
            isSuspended = false
            center.post(name: PlatformLifecycle.didWake, object: nil)
        }
        startReachabilityIfAllowed()
    }

    private func startReachabilityIfAllowed() {
        guard !startedReachability, reachabilityAllowed() else { return }
        startedReachability = true
        startReachability()
    }

    /// `id` nil: the system's expiry, which ends whatever runs.
    private func endBackgroundTask(_ id: Int?) {
        guard let running = backgroundTask, id == nil || id == running else { return }
        backgroundTask = nil
        backgroundTasks.end(running)
    }
}
