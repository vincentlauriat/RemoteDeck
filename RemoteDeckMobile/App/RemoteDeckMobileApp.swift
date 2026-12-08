import SwiftUI

/// The iOS / iPadOS app (Step 10). It builds the same launch wiring as the Mac (`AppComposition`:
/// stores, Keychain, services, sync) and shows the Library as a stack on a narrow screen (iPhone, Duo
/// folded) and a split view on a wide one (Duo unfolded, iPad); on iPad each session has its own window. Leaving the foreground closes the
/// sessions cleanly and coming back reconnects them (`ForegroundLifecycle`, T10.6).
@main
struct RemoteDeckMobileApp: App {
    @State private var settings: AppSettings
    @State private var library: MachineLibraryModel
    @State private var sessions: SessionManager
    @State private var reachability: ReachabilityMonitor
    @State private var notificationRouter: StatusNotificationRouter
    @State private var notificationPermission: NotificationPermissionModel
    @State private var sync: LibrarySync
    @State private var lifecycle: ForegroundLifecycle
    @Environment(\.scenePhase) private var scenePhase
    private let app: AppComposition

    init() {
        // Explicit clipboard (T10.5b): the sessions never read or write a pasteboard on their own; the screen's
        // Paste button and "Copy Remote Clipboard" (`DeviceClipboard`) are the only paths, each on a tap.
        let app = AppComposition(systemPasteboard: { InMemoryPasteboard() }, clipboardMode: .explicit)
        self.app = app
        _settings = State(initialValue: app.settings)
        _library = State(initialValue: app.library)
        _sessions = State(initialValue: app.sessions)
        _reachability = State(initialValue: app.reachability)
        _notificationRouter = State(initialValue: app.notificationRouter)
        _notificationPermission = State(initialValue: app.notificationPermission)
        _sync = State(initialValue: app.sync)
        let settings = app.settings
        let startsReachability = app.startsReachabilityInForeground
        _lifecycle = State(initialValue: ForegroundLifecycle(
            center: PlatformLifecycle.systemCenter, backgroundTasks: ApplicationBackgroundTasks(),
            suspensionsFinished: { [sessions = app.sessions] in await sessions.suspensionsFinished() },
            startReachability: { [reachability = app.reachability] in reachability.start() },
            reachabilityAllowed: { startsReachability && settings.onboardingCompleted }))
    }

    var body: some Scene {
        WindowGroup(id: MobileSessionWindow.libraryID) {
            shared(MobileLibraryView(model: library, app: app))
                .onChange(of: settings.onboardingCompleted) { _, done in
                    if done { lifecycle.reachabilityMayStart() }
                }
        }
        // On the library scene, the one every device has: `scenePhase` is the app's aggregate phase.
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: lifecycle.phaseChanged(.active)
            case .background: lifecycle.phaseChanged(.background)
            default: lifecycle.phaseChanged(.inactive)
            }
        }
        // iPad (T10.8): one session per window, opened by the library's Connect with the machine's id.
        WindowGroup(id: MobileSessionWindow.id, for: UUID.self) { $machineID in
            shared(MobileSessionWindow(machineID: machineID))
        }
    }

    /// The environment every window shares.
    private func shared(_ content: some View) -> some View {
        content
            .environment(settings)
            .environment(sessions)
            .environment(reachability)
            .environment(notificationRouter)
            .environment(notificationPermission)
            .environment(sync)
            .preferredColorScheme(settings.appearance.colorScheme)
            .modelContainer(app.container)
    }
}
