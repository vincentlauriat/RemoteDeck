import AppKit
import SwiftUI
import SwiftData
import UserNotifications
import ClaudeKit
import RemoteDeckCore

@main
struct RemoteDeckApp: App {
    /// ⌘Q waits for the remote resolution restores (`RemoteResolution+macOS.swift`).
    @NSApplicationDelegateAdaptor(RemoteDeckAppDelegate.self) private var appDelegate
    @State private var settings: AppSettings
    @State private var library: MachineLibraryModel
    @State private var sessions: SessionManager
    @State private var reachability: ReachabilityMonitor
    @State private var notificationRouter: StatusNotificationRouter
    @State private var notificationPermission: NotificationPermissionModel
    @State private var sync: LibrarySync
    @State private var history = SessionHistoryModel(exporter: SavePanelExporter())
    /// The Menu Bar Extra; never inserted while the hosted tests run.
    @State private var showsMenuBarExtra = !LibraryStore.isRunningTests()
    /// `UNUserNotificationCenter` keeps its delegate weakly.
    private let notificationDelegate: StatusNotificationDelegate?
    private let watchFeed: WatchTargetFeed
    private let container: ModelContainer
    private let storeError: String?
    private let onboardingLaunch: OnboardingLaunch
    private let notificationAuthorizer: any NotificationAuthorizing
    private let tester: any ConnectionTester
    private let sshTester: any SSHTester
    private let makeDiscovery: @MainActor () -> DiscoveryService
    private let apiKeyChecker: any APIKeyChecking
    /// The Apple model's availability (Settings › Assistant); fixed under XCTest and the demo.
    private let appleStatus: AppleModelStatus
    /// Sparkle (T6.3): started only in a Release build outside XCTest and the debug modes.
    private let updater: AppUpdater
    /// Help (⌘?) and What's New… (AppFlow › Help and What's New): fetched from GitHub only when their
    /// window appears; never under XCTest (`HelpSource.disabled`) nor in a debug mode (sample pages).
    @State private var help: HelpModel
    @State private var whatsNew: HelpModel

    init() {
        let app = AppComposition(systemPasteboard: { SystemPasteboard() })
        #if DEBUG
        if LibraryDemo.isEnabled { LibraryDemo.suppressAccessibilityPrompt() }
        #endif
        _settings = State(initialValue: app.settings)
        _library = State(initialValue: app.library)
        _sessions = State(initialValue: app.sessions)
        _reachability = State(initialValue: app.reachability)
        _notificationRouter = State(initialValue: app.notificationRouter)
        _notificationPermission = State(initialValue: app.notificationPermission)
        _sync = State(initialValue: app.sync)
        notificationDelegate = app.notificationDelegate
        watchFeed = app.watchFeed
        container = app.container
        storeError = app.storeError
        onboardingLaunch = app.onboardingLaunch
        notificationAuthorizer = app.notificationAuthorizer
        tester = app.tester
        sshTester = app.sshTester
        makeDiscovery = app.makeDiscovery
        apiKeyChecker = app.apiKeyChecker
        appleStatus = app.appleStatus
        updater = AppUpdater(launch: UpdaterLaunch.resolve(isRunningTests: LibraryStore.isRunningTests(),
                                                           isDebugBuild: UpdaterLaunch.isDebugBuild,
                                                           demoMode: app.demoMode,
                                                           framebufferDebugMode: app.framebufferDebugMode))
        let helpTransport = HelpSource.appTransport(for: HelpSource.resolve(
            isRunningTests: LibraryStore.isRunningTests(), demoMode: app.demoMode,
            framebufferDebugMode: app.framebufferDebugMode))
        _help = State(initialValue: HelpModel(page: .help, transport: helpTransport))
        _whatsNew = State(initialValue: HelpModel(page: .whatsNew, transport: helpTransport))
        if let resolution = app.resolution {
            RemoteDeckAppDelegate.restoresBeforeQuit = { resolution.restoreAllBeforeQuit() }
        }
    }

    var body: some Scene {
        Window(settings.t("app_name"), id: LibraryWindow.id) {
            LibraryView(model: library, tester: tester, sshTester: sshTester, makeDiscovery: makeDiscovery, storeError: storeError,
                        onboardingLaunch: onboardingLaunch, notificationAuthorizer: notificationAuthorizer)
                .environment(settings)
                .environment(sessions)
                .environment(reachability)
                .environment(notificationRouter)
                .environment(notificationPermission)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
        .modelContainer(container)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 960, height: 640)
        // At every launch, even when state restoration has no window to bring back (after a
        // killed run, or when only session windows were open: those are never restored).
        .defaultLaunchBehavior(.presented)
        // Window › Library (⌘0) opens it: no second, automatic entry in the Window menu. Before
        // `.commands`, so only the scene's own menu item goes, not the commands added below.
        .commandsRemoved()
        .commands {
            UpdateCommands(settings: settings, updater: updater)
            LibraryCommands(settings: settings)
            SessionTabCommands(settings: settings, sessions: sessions)
            FileTransferCommands(settings: settings)
            TerminalAssistantCommands(settings: settings)
            HelpCommands(settings: settings)
        }

        // One window per machine, each a native tab of the Session Window (`SessionTabs`); opening a
        // machine that has one selects its tab.
        WindowGroup(id: SessionWindow.id, for: UUID.self) { $machineID in
            if let machineID {
                SessionWindowView(machineID: machineID)
                    .environment(settings)
                    .environment(sessions)
                    // Edit credentials opens the Machine Editor, whose Watch note reads it.
                    .environment(notificationPermission)
                    .preferredColorScheme(settings.appearance.colorScheme)
            } else {
                EmptySessionWindowView()
            }
        }
        .modelContainer(container)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1280, height: 800)
        // Never reopened at launch: that would reconnect to a host (and could show the
        // Accessibility prompt) without the user asking.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        // Session History View (T4.6): Window › Session History (⌘Y), or the Menu Bar Extra.
        Window(settings.t("history_title"), id: HistoryWindow.id) {
            SessionHistoryView(model: history)
                .environment(settings)
                .environment(sessions)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
        .modelContainer(container)
        .defaultSize(width: 1000, height: 600)
        // `-LibraryDemo history` opens it from the Library Window.
        .defaultLaunchBehavior(.suppressed)
        // Window › Session History (⌘Y) and the Library toolbar open it; no duplicate entry.
        .commandsRemoved()

        // Help and What's New (AppFlow › Help and What's New): never opened nor restored at launch,
        // so nothing is fetched until the user asks.
        Window(settings.t("help_window_title"), id: HelpWindow.helpID) {
            HelpWindowView(model: help)
                .environment(settings)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
        .defaultSize(width: 760, height: 720)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        // Help › RemoteDeck Help opens it: not listed again in the Window menu.
        .commandsRemoved()
        Window(settings.t("whats_new_window_title"), id: HelpWindow.whatsNewID) {
            HelpWindowView(model: whatsNew)
                .environment(settings)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
        .defaultSize(width: 760, height: 620)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()

        // Menu Bar Extra (T4.6): favorites and recent machines, Open Library, Session History, Quit.
        MenuBarExtra(settings.t("app_name"), systemImage: "display.2", isInserted: $showsMenuBarExtra) {
            MenuBarContentView()
                .environment(settings)
                .environment(sessions)
                .modelContainer(container)
        }
        .menuBarExtraStyle(.menu)

        // Réglages via la scène native macOS (⌘,).
        Settings {
            SettingsView(apiKeyChecker: apiKeyChecker, appleStatus: appleStatus)
                .environment(settings)
                .environment(notificationPermission)
                .environment(sync)
        }

        #if DEBUG
        Window("Framebuffer Debug", id: "framebuffer-debug") {
            FramebufferDebugView()
        }
        .defaultSize(width: 1280, height: 760)
        .defaultLaunchBehavior(FramebufferDebug.mode == nil ? .suppressed : .presented)
        #endif
    }
}
