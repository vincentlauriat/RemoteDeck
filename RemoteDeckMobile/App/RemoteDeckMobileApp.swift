import SwiftUI

/// The iOS / iPadOS app (Step 10). It builds the same launch wiring as the Mac (`AppComposition`:
/// stores, Keychain, services, sync) and shows the Library as a stack on a narrow screen (iPhone, Duo
/// folded) and a split view on a wide one (Duo unfolded, iPad). Sessions arrive in T10.4 / T10.5.
@main
struct RemoteDeckMobileApp: App {
    @State private var settings: AppSettings
    @State private var library: MachineLibraryModel
    @State private var sessions: SessionManager
    @State private var reachability: ReachabilityMonitor
    @State private var notificationRouter: StatusNotificationRouter
    @State private var notificationPermission: NotificationPermissionModel
    @State private var sync: LibrarySync
    private let app: AppComposition

    init() {
        // No clipboard path on iOS before T10.5 (explicit send/receive): never the system pasteboard.
        let app = AppComposition(systemPasteboard: { InMemoryPasteboard() })
        self.app = app
        _settings = State(initialValue: app.settings)
        _library = State(initialValue: app.library)
        _sessions = State(initialValue: app.sessions)
        _reachability = State(initialValue: app.reachability)
        _notificationRouter = State(initialValue: app.notificationRouter)
        _notificationPermission = State(initialValue: app.notificationPermission)
        _sync = State(initialValue: app.sync)
    }

    var body: some Scene {
        WindowGroup {
            MobileLibraryView(model: library, app: app)
                .environment(settings)
                .environment(sessions)
                .environment(reachability)
                .environment(notificationRouter)
                .environment(notificationPermission)
                .environment(sync)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
        .modelContainer(app.container)
    }
}
