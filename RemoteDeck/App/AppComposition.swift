import Foundation
import RFBKit
import SwiftData
import UserNotifications
import ClaudeKit
import RemoteDeckCore

/// Everything the app builds at launch (stores, Keychain, services, session manager, reachability,
/// sync, notifications), shared by the macOS and iOS apps (T10.3). Each app adds what is its own:
/// macOS the updater, Help windows, history export and the Accessibility prompt policy; the system
/// pasteboard comes from the platform. The hosted tests and every `-LibraryDemo` mode get the same
/// in-memory, network-free wiring on both platforms.
@MainActor
final class AppComposition {
    let settings: AppSettings
    let library: MachineLibraryModel
    let sessions: SessionManager
    let reachability: ReachabilityMonitor
    let notificationRouter: StatusNotificationRouter
    let notificationPermission: NotificationPermissionModel
    let sync: LibrarySync
    /// `UNUserNotificationCenter` keeps its delegate weakly.
    let notificationDelegate: StatusNotificationDelegate?
    let watchFeed: WatchTargetFeed
    let container: ModelContainer
    let storeError: String?
    let onboardingLaunch: OnboardingLaunch
    /// iOS: the status dots start from `ForegroundLifecycle`, not at launch (never under the hosted tests,
    /// nor in a demo mode but `watch`). Always false on the Mac, which starts them at launch.
    let startsReachabilityInForeground: Bool
    let notificationAuthorizer: any NotificationAuthorizing
    let tester: any ConnectionTester
    let sshTester: any SSHTester
    let makeDiscovery: @MainActor () -> DiscoveryService
    let apiKeyChecker: any APIKeyChecking
    /// Remote resolution (design 2026-12-07, Step 11): the macOS app's coordinator, so its delegate
    /// waits for the restores on ⌘Q. Nil on iOS, where a session never adapts the remote resolution.
    let resolution: RemoteResolutionCoordinator?
    /// The Apple model's availability (Settings › Assistant); fixed under XCTest and the demo.
    let appleStatus: AppleModelStatus
    /// The `-LibraryDemo` / `-FramebufferDebug` mode of this launch (Debug builds only), for the app's
    /// own launch decisions (updater, Help).
    let demoMode: String?
    let framebufferDebugMode: String?

    /// `systemPasteboard`: the platform's pasteboard, used only in a normal launch.
    /// `clipboardMode`: `.explicit` on iOS (nothing leaves or lands without a tap).
    init(systemPasteboard: @MainActor () -> any ClipboardPasteboard, clipboardMode: ClipboardBridge.Mode = .automatic) {
        // The hosted RemoteDeckTests run inside this app: never open the user's on-disk store then.
        var inMemory = LibraryStore.isRunningTests()
        #if DEBUG
        inMemory = inMemory || LibraryDemo.isEnabled
        #endif
        // iCloud Sync (T4.3): the Library store mirrors to CloudKit when the setting was on at launch
        // (a change applies at the next launch), only in a build signed with the container.
        let isEntitled = CloudSyncEntitlement.isPresent
        let syncContainer = LibraryStore.cloudKitContainer(
            syncEnabled: UserDefaults.standard.bool(forKey: AppSettings.Key.iCloudSyncEnabled),
            isInMemory: inMemory, isEntitled: isEntitled)
        let opened = LibraryStore.open(inMemory: inMemory, cloudKitContainer: syncContainer)
        let container = opened.container
        let isInMemory = opened.isInMemory
        self.container = container
        var storeError = opened.error.map { String(describing: $0) }
        var demoMode: String?
        var framebufferDebugMode: String?
        #if DEBUG
        demoMode = LibraryDemo.mode
        #if os(macOS)
        framebufferDebugMode = FramebufferDebug.mode   // the synthetic framebuffer window is Mac only
        #endif
        #endif
        self.demoMode = demoMode
        self.framebufferDebugMode = framebufferDebugMode
        onboardingLaunch = OnboardingLaunch.resolve(isRunningTests: LibraryStore.isRunningTests(),
                                                    demoMode: demoMode, framebufferDebugMode: framebufferDebugMode)
        // The hosted tests and the demo never read or write the user's API key.
        var apiKeys: any APIKeyStore = inMemory ? InMemoryAPIKeyStore() : KeychainAPIKeyStore()
        var claudeClient = MessagesClient()
        // Apple (on device): the hosted tests and every demo mode never touch the real model, only a
        // fixed "available" answer; the real one is read in a normal launch.
        let appleStatus = AppleModelStatus(checker: inMemory ? FixedAppleModelChecker(reason: nil)
                                                             : SystemAppleModelChecker() as any AppleModelChecking)
        var makeAppleEngine: @MainActor @Sendable () -> any AssistantEngine = { AppleAssistant.makeEngine(status: appleStatus) }
        if inMemory { makeAppleEngine = { AppleAssistant.inertEngine() } }
        // The terminal assistant's Apple provider: the same rule (never the real model under the hosted
        // tests or in a demo mode).
        var makeAppleTerminalEngine: @MainActor @Sendable () -> any TerminalAssistantEngine = {
            AppleAssistant.makeTerminalEngine(status: appleStatus)
        }
        if inMemory { makeAppleTerminalEngine = { AppleAssistant.inertTerminalEngine() } }
        // `-LibraryDemo assistant-apple` shows the Apple provider without changing the stored setting.
        #if DEBUG
        let forcedProvider: AssistantProvider? = LibraryDemo.scriptsAppleAssistant ? .appleOnDevice : nil
        #else
        let forcedProvider: AssistantProvider? = nil
        #endif
        var notificationAuthorizer: any NotificationAuthorizing = UserNotificationAuthorizer()
        let passwords = LibraryStore.passwordStore(isInMemory: isInMemory)
        // "Connect anyway" over the Internet (T5.3 H1): the user's defaults, except under the hosted
        // tests and the demo, which never write them.
        let publicConsents: any PublicAddressConsents = inMemory
            ? InMemoryPublicAddressConsents() : UserDefaultsPublicAddressConsents()
        // SSH machines: `~/.ssh` access, trusted host keys and secrets, in memory under the hosted
        // tests and the demo (no panel, no `~/.ssh`, no defaults), secrets following the library.
        var ssh = SSHServices.app(usesUserState: !inMemory, isInMemory: isInMemory)
        #if DEBUG
        // The demo's `~/.ssh` (a demo key and `config`), in memory like the rest (`-LibraryDemo ssh`).
        if LibraryDemo.isEnabled { ssh = LibraryDemo.sshServices() }
        #endif
        library = MachineLibraryModel(context: container.mainContext, passwords: passwords,
                                      publicConsents: publicConsents, ssh: ssh)
        var tester: any ConnectionTester = RFBConnectionTester()
        var sshTester: any SSHTester = SSHConnectionTester()
        var makeConnection: @MainActor (SessionTarget) -> any SessionConnection = SessionManager.rfbConnection
        var makeSSHConnection: @MainActor (SessionTarget) -> any SSHSessionConnection = SessionManager.sshConnection
        // The hosted tests never touch the real pasteboard.
        var pasteboard: any ClipboardPasteboard = LibraryStore.isRunningTests() ? InMemoryPasteboard() : systemPasteboard()
        // Built when the Discovery Panel opens: nothing browses the network before that.
        var makeDiscovery: @MainActor () -> DiscoveryService = {
            DiscoveryService(browsers: NWBonjourBrowserFactory(), resolver: DNSSDResolver(),
                             excludedHosts: LocalHost.bonjourNames)
        }
        #if DEBUG
        if LibraryDemo.isEnabled {
            if LibraryDemo.seedsLibrary { LibraryDemo.seed(container.mainContext) }
            if LibraryDemo.showsHistory { LibraryDemo.seedHistory(container.mainContext, now: .now) }
            if LibraryDemo.simulatesStoreError { storeError = LibraryDemo.storeError }
            notificationAuthorizer = LibraryDemo.NotificationAuthorizer()   // never the system prompt
            tester = LibraryDemo.Tester()
            sshTester = LibraryDemo.SSHTester()
            makeConnection = LibraryDemo.connection   // never the network: the sample hosts are not real
            makeSSHConnection = LibraryDemo.sshConnection   // `SSHDemoConnection`: never a socket
            pasteboard = InMemoryPasteboard()         // nor the user's clipboard
            makeDiscovery = LibraryDemo.discovery
            if LibraryDemo.scriptsAssistant {
                apiKeys = InMemoryAPIKeyStore(key: LibraryDemo.assistantKey)
                claudeClient = LibraryDemo.assistantClient()   // scripted answers: never the API
            }
            if LibraryDemo.scriptsAppleAssistant {
                // Scripted steps and OCR: never the model; the stored provider is left as it is.
                makeAppleEngine = { LibraryDemo.appleEngine() }
            }
        }
        #endif
        var settingsDefaults = UserDefaults.standard
        #if DEBUG
        if LibraryDemo.showsSync { settingsDefaults = LibraryDemo.syncDefaults() }
        #endif
        let settings = AppSettings(defaults: settingsDefaults, apiKeys: apiKeys)
        self.settings = settings
        // Retention (BackendSchema › Retention and deletion): only the on-disk store, so never under the
        // hosted tests or a demo mode (both in memory). Best effort: a failure leaves the rows for next time.
        if !isInMemory {
            _ = try? HistoryRetention.purge(container.mainContext, now: .now, historyDays: settings.historyRetentionDays)
        }
        apiKeyChecker = claudeClient
        self.appleStatus = appleStatus
        self.tester = tester
        self.sshTester = sshTester
        self.makeDiscovery = makeDiscovery
        self.storeError = storeError
        self.notificationAuthorizer = notificationAuthorizer
        // Resilience (T5.1): the hosted tests never watch the network path or sleep and wake; demo
        // modes see the network as always there and ignore sleep, except `resilience`, which keeps
        // the real path and the real sleep and wake.
        var sessionPath: (any NetworkPathMonitoring)? = LibraryStore.isRunningTests() ? nil : NWNetworkPathMonitor(countsRequiresConnection: true)
        var powerCenter: NotificationCenter? = LibraryStore.isRunningTests() ? nil : PlatformLifecycle.systemCenter
        #if DEBUG
        if LibraryDemo.isEnabled && !LibraryDemo.simulatesDrops {
            sessionPath = LibraryDemo.AlwaysOnlinePath()
            powerCenter = nil
        }
        #endif
        #if os(macOS)
        // Remote resolution (design 2026-12-07): the ledger in the user's defaults and the real SSH
        // adjuster, except under the hosted tests and in every demo mode (in memory, scripted).
        let resolutionLedger: any RemoteResolutionLedger = inMemory
            ? InMemoryRemoteResolutionLedger() : UserDefaultsRemoteResolutionLedger()
        var adjuster: any RemoteDisplayAdjusting = inMemory
            ? FakeRemoteDisplayAdjuster(ledger: resolutionLedger)
            : SSHRemoteDisplayAdjuster(context: container.mainContext, resolver: ssh.resolver(passwords: passwords),
                                       trust: ssh.trustedHostKeys, ledger: resolutionLedger)
        #if DEBUG
        if LibraryDemo.isEnabled { adjuster = LibraryDemo.resolutionAdjuster(ledger: resolutionLedger) }
        #endif
        let resolution: RemoteResolutionCoordinator? = RemoteResolutionCoordinator(
            adjuster: adjuster, ledger: resolutionLedger,
            viewport: { ClientViewport.sessionWindowOnCurrentScreen() })
        #else
        let resolution: RemoteResolutionCoordinator? = nil
        #endif
        self.resolution = resolution
        var resilience = SessionResilience()
        #if !os(macOS)
        // Back to the foreground the network is usually there already (no Wi-Fi to rejoin as after the
        // Mac's sleep): a short grace, and a path still missing makes the session wait for it.
        resilience.wakeGrace = .seconds(1)
        #endif
        let sessions = SessionManager(context: container.mainContext, passwords: passwords,
                                      tester: tester, makeConnection: makeConnection,
                                      pasteboard: pasteboard, clipboardMode: clipboardMode,
                                      makeAssistant: { [claudeClient, makeAppleEngine, forcedProvider] session in
            // The provider read when a conversation starts (Settings › Assistant).
            AssistantModel(port: session, provider: { forcedProvider ?? settings.assistantProvider }) { provider in
                switch provider {
                case .claude: ClaudeEngine(client: claudeClient, apiKey: { settings.anthropicAPIKey })
                case .appleOnDevice, .applePrivateCloud: makeAppleEngine()
                }
            }
        }, resilience: resilience, path: sessionPath, workspaceCenter: powerCenter, publicConsents: publicConsents,
                                      ssh: ssh, makeSSHConnection: makeSSHConnection, sshTester: sshTester,
                                      makeTerminalAssistant: { [claudeClient, makeAppleTerminalEngine, forcedProvider, pasteboard] terminal in
            #if DEBUG
            // `-LibraryDemo ssh-assistant`: a scripted engine, never a request or the Apple model.
            if LibraryDemo.scriptsTerminalAssistant {
                return TerminalAssistantModel(port: terminal, provider: { .claude },
                                              makeEngine: { _ in LibraryDemo.terminalAssistantEngine() },
                                              pasteboard: pasteboard)
            }
            #endif
            // Terminal tabs (SSH): the same provider setting, read between conversations.
            return TerminalAssistantModel(port: terminal, provider: { forcedProvider ?? settings.assistantProvider },
                                          makeEngine: { provider in
                switch provider {
                case .claude: TerminalClaudeEngine(client: claudeClient, apiKey: { settings.anthropicAPIKey })
                case .appleOnDevice, .applePrivateCloud: makeAppleTerminalEngine()
                }
            }, pasteboard: pasteboard)
        }, resolution: resolution, checkLocalNetwork: { [inMemory] host, port in
            // T10.6b: one 1 s probe after a failed SSH open (never under the tests or in a demo mode,
            // whose connections are fakes and never fail for the network).
            guard !inMemory, let port = UInt16(exactly: port) else { return false }
            // At most 2 s overall (the 1 s connect timeout does not bound name resolution).
            return await withTaskGroup(of: Bool.self) { group in
                group.addTask { await TCPProbe.probe(host: host, port: port, connectTimeout: 1) == .localNetworkDenied }
                group.addTask { try? await Task.sleep(for: .seconds(2)); return false }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
        })
        self.sessions = sessions
        // Restores a previous run left due (it quit too fast or crashed): never under the hosted tests
        // or in a demo mode.
        if !inMemory { sessions.retryPendingResolutionRestores() }

        // Status Notifications (T4.5). The hosted tests never probe, post or read the notification
        // setting; demo modes never touch the network or Notification Center (`-LibraryDemo watch` fakes both).
        let isRunningTests = LibraryStore.isRunningTests()
        var monitorsReachability = !isRunningTests
        var usesNotificationCenter = !isRunningTests
        var poster: any NotificationPosting = isRunningTests
            ? SilentNotificationPoster() : UserNotificationPoster(t: { settings.t($0) })
        var probe: any ReachabilityProbe = TCPReachabilityProbe()
        var path: any NetworkPathMonitoring = NWNetworkPathMonitor()
        var configuration = ReachabilityMonitor.Configuration()
        #if !os(macOS)
        // Back to the foreground the network is usually there already (T10.6): the dots probe again soon.
        configuration.wakeGrace = .seconds(2)
        #endif
        #if DEBUG
        if LibraryDemo.isEnabled {
            monitorsReachability = LibraryDemo.watchesMachines
            usesNotificationCenter = false
            // Only `watch` pretends notifications are allowed; the other modes never post.
            poster = LibraryDemo.watchesMachines ? LibraryDemo.WatchPoster(t: { settings.t($0) })
                                                 : SilentNotificationPoster()
            probe = LibraryDemo.WatchProbe()
            path = LibraryDemo.AlwaysOnlinePath()
            configuration = LibraryDemo.watchConfiguration
        }
        #endif
        let reachability = ReachabilityMonitor(
            probe: probe, path: path, poster: poster, configuration: configuration,
            notificationsEnabled: { settings.notificationsEnabled },
            sessionState: { [sessions] id in sessions.watchedState(id) })
        self.reachability = reachability
        let watchFeed = WatchTargetFeed(context: container.mainContext, monitor: reachability)
        self.watchFeed = watchFeed

        // The account status only for the real on-disk app (never a `CKContainer` under the hosted
        // tests, in a demo mode or in an unentitled build); the merge only while the store syncs.
        var statusProvider: (any CloudAccountStatusProviding)? = !isInMemory && isEntitled
            ? CloudKitAccountStatusProvider(containerIdentifier: RemoteDeckSchema.cloudKitContainerIdentifier) : nil
        var syncActive = opened.syncsWithICloud
        var syncEntitled = isEntitled
        #if DEBUG
        if LibraryDemo.showsSync {
            statusProvider = LibraryDemo.accountStatus
            syncActive = LibraryDemo.syncsInDemo
            syncEntitled = true
        }
        #endif
        let merger = opened.syncsWithICloud
            ? LibraryMerger(context: container.mainContext, passwords: passwords, sshSecrets: ssh.secrets,
                            trustedHostKeys: ssh.trustedHostKeys,
                            hasSession: { [sessions] id in sessions.hasSession(id) })
            : nil
        let sync = LibrarySync(isActive: syncActive, isEntitled: syncEntitled,
                               openError: opened.syncError.map { String(describing: $0) },
                               statusProvider: statusProvider, merger: merger,
                               onRemoteChange: { [watchFeed] in watchFeed.refresh() })
        self.sync = sync
        if !isRunningTests { sync.start() }
        #if DEBUG
        if LibraryDemo.showsSync { LibraryDemo.simulateSync(sync) }
        #endif
        // Keychain (T4.3): once the build has a keychain access group, items an older build left in
        // the file keychain move to the data-protection keychain, local passwords to iCloud Keychain.
        // Detached: a file-keychain item that asks for its keychain password never holds the main actor.
        if !isInMemory {
            let machines = (try? container.mainContext.fetch(FetchDescriptor<Machine>())) ?? []
            let ids = machines.map(\.id)
            let sshIDs = machines.filter { $0.kindValue == .ssh }.map(\.id)
            let keychain = KeychainStore.app
            Task.detached(priority: .utility) { keychain.migrateAtLaunch(machineIDs: ids, sshMachineIDs: sshIDs) }
        }
        let router = StatusNotificationRouter()
        notificationRouter = router
        notificationPermission = NotificationPermissionModel(poster: poster, authorizer: notificationAuthorizer)
        if usesNotificationCenter {
            // Before launch ends, so a click that launches the app reaches the router.
            let delegate = StatusNotificationDelegate(router: router)
            UNUserNotificationCenter.current().delegate = delegate
            notificationDelegate = delegate
        } else {
            notificationDelegate = nil
        }
        #if os(macOS)
        startsReachabilityInForeground = false
        if monitorsReachability { reachability.start() }
        #else
        // iOS (T10.6): no probe at launch. Probes open sockets (and may raise the Local Network prompt)
        // before onboarding explains it: `ForegroundLifecycle` starts the monitor at the first `.active`
        // once onboarding is done, and the background pauses it (spec › Lifecycle and network).
        startsReachabilityInForeground = monitorsReachability
        #endif
    }
}
