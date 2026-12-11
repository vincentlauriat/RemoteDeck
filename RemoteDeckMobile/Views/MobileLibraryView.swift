import SwiftUI
import SwiftData
import RemoteDeckCore

/// The Library on iOS (AppFlow › Library on iOS): the Mac's sections (Favorites, groups, ungrouped)
/// in a `NavigationSplitView`, which collapses to a stack on a compact width (iPhone, Duo folded) and
/// shows the list beside the machine on a regular width (Duo unfolded, iPad). The Machine Editor,
/// Discovery Panel, Onboarding Sheet and Settings are the Mac's views, presented as sheets.
struct MobileLibraryView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SessionManager.self) private var sessions
    @Environment(ReachabilityMonitor.self) private var reachability
    @Environment(StatusNotificationRouter.self) private var notificationRouter
    /// iPad (T10.8): a session opens in its own window; iPhone and the Duo show it full screen.
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.openWindow) private var openWindow
    @Query private var machines: [Machine]
    @Query private var groups: [MachineGroup]
    @Bindable var model: MachineLibraryModel
    let app: AppComposition

    @State private var editorRequest: EditorRequest?
    @State private var discoveryRequest: DiscoveryRequest?
    /// The row whose "Add" closed the Discovery Panel: the editor opens once the panel is gone.
    @State private var pendingDiscovered: DiscoveredMachine?
    @State private var onboarding: OnboardingModel?
    /// The model of the sheet on screen, kept until its dismissal (`onboarding` is nil by then).
    @State private var presentedOnboarding: OnboardingModel?
    @State private var showsSettings = false
    @State private var pendingDelete: Machine?
    /// The SSH machine whose terminal is on screen (full screen until Disconnect).
    @State private var openTerminal: OpenTerminal?
    /// The Mac, VNC or computer use machine whose screen is on screen (full screen until Disconnect).
    @State private var openScreen: OpenScreen?
    /// `-LibraryDemo ssh | session | public`: its session opens once (a full-screen cover may run
    /// `onAppear` again).
    /// Once per app, not per view: on the Duo iOS may restore an old session scene beside the library
    /// scene, and both show this view (T10.9). The onboarding and the demo sessions must not run twice.
    @MainActor private static var demoSessionOpened = false
    @MainActor private static var onboardingOffered = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationTitle(settings.t("app_name"))
                .toolbar { toolbar }
        } detail: {
            NavigationStack { detail }
        }
        .searchable(text: $model.searchText, prompt: settings.t("search_placeholder"))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let storeError = app.storeError { storeBanner(storeError) }
        }
        .sheet(item: $onboarding, onDismiss: onboardingDismissed) { model in
            OnboardingSheetView(model: model) { _ in onboarding = nil }
                .interactiveDismissDisabled()
        }
        .sheet(item: $discoveryRequest, onDismiss: openPendingDiscovered) { request in
            DiscoveryPanelView(model: request.model, libraryKeys: Set(machines.map(\.normalizedKey))) { found in
                pendingDiscovered = found
                discoveryRequest = nil
            }
        }
        .sheet(item: $editorRequest) { request in
            NavigationStack {
                MachineEditorView(model: request.model) { saved in model.selection = saved.id }
            }
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                SettingsView(apiKeyChecker: app.apiKeyChecker, appleStatus: app.appleStatus)
                    .navigationTitle(settings.t("settings_title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(settings.t("mobile_done")) { showsSettings = false }
                        }
                    }
            }
        }
        .confirmationDialog(
            settings.t("delete_confirm_title", pendingDelete?.name ?? ""),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { machine in
            Button(settings.t("delete_button"), role: .destructive) { model.delete(machine) }
            Button(settings.t("cancel"), role: .cancel) {}
        } message: { _ in
            Text(settings.t("delete_confirm_message"))
        }
        .fullScreenCover(item: $openTerminal) { open in
            MobileTerminalSessionView(terminal: open.terminal, machineID: open.id) { closeTerminal(open.id) }
        }
        .onChange(of: openTerminal.map { sessions.hasSession($0.id) }) { _, live in
            // The session ended without this screen (its machine was deleted): the screen goes too.
            if live == false { openTerminal = nil }
        }
        .fullScreenCover(item: $openScreen) { open in
            MobileScreenSessionView(session: open.session, machineID: open.id) { closeSession(open.id) }
        }
        .onChange(of: openScreen.map { sessions.hasSession($0.id) }) { _, live in
            if live == false { openScreen = nil }
        }
        .alert(settings.t("error_title"), isPresented: alertBinding) {
            Button(settings.t("ok")) { dismissAlerts() }
        } message: {
            Text(alertMessage)
        }
        .onChange(of: notificationRouter.pending, initial: true) { openFromNotification() }
        .onAppear {
            if onboarding == nil, !Self.onboardingOffered {
                Self.onboardingOffered = true
                onboarding = app.onboardingLaunch.makeModel(settings: settings,
                                                            authorizer: app.notificationAuthorizer)
                presentedOnboarding = onboarding
            }
            #if DEBUG
            if LibraryDemo.opensEditor { openEditor(for: machines.sorted { $0.name < $1.name }.first) }
            if LibraryDemo.opensDiscovery { openDiscovery() }
            if LibraryDemo.showsSync { showsSettings = true }
            if !Self.demoSessionOpened, opensSessionWindows, LibraryDemo.opensSessions {
                Self.demoSessionOpened = true
                for name in Array(Set(LibraryDemo.sessionMachineNames)).sorted().prefix(2) {
                    if let machine = machines.first(where: { $0.name == name }) { connect(machine) }
                }
            }
            if !Self.demoSessionOpened, let name = demoSessionMachineName,
               let machine = machines.first(where: { $0.name == name }) {
                Self.demoSessionOpened = true
                connect(machine)
            }
            #endif
        }
    }

    // MARK: List

    private var sections: [LibrarySection] {
        MachineLibraryModel.sections(machines: machines, groups: groups, query: model.searchText, t: settings.t)
    }

    private var sidebar: some View {
        List(selection: $model.selection) {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.machines) { machine in
                        NavigationLink(value: machine.id) {
                            MachineRowView(machine: machine, isConnecting: sessions.isConnecting(machine.id),
                                           status: status(of: machine))
                        }
                        .swipeActions(edge: .trailing) {
                            Button(settings.t("delete"), role: .destructive) { pendingDelete = machine }
                            Button(settings.t("edit")) { openEditor(for: machine) }
                        }
                        .contextMenu {
                            Button(settings.t("connect")) { connect(machine) }
                                .disabled(!machine.canConnect)
                            Button(settings.t("edit")) { openEditor(for: machine) }
                            Button(settings.t("delete"), role: .destructive) { pendingDelete = machine }
                        }
                    }
                }
            }
        }
        .overlay {
            if machines.isEmpty {
                emptyLibrary
            } else if sections.allSatisfy(\.machines.isEmpty) && !model.searchText.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label(settings.t("empty_library_title"), systemImage: "desktopcomputer")
        } actions: {
            Button(settings.t("empty_library_add")) { openEditor(for: nil) }
                .buttonStyle(.borderedProminent)
            Button(settings.t("empty_library_discover")) { openDiscovery() }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let machine = machine(model.selection) {
            ScrollView {
                MachineDetailView(machine: machine, status: status(of: machine),
                                  onConnect: { connect(machine) }, onEdit: { openEditor(for: machine) })
            }
            .navigationTitle(machine.name)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView(
                settings.t("no_selection_title"),
                systemImage: "sidebar.left",
                description: Text(settings.t("no_selection_desc"))
            )
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showsSettings = true } label: {
                Label(settings.t("settings_title"), systemImage: "gearshape")
            }
            .keyboardShortcut(libraryShortcut(","))
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { openDiscovery() } label: {
                Label(settings.t("discover"), systemImage: "antenna.radiowaves.left.and.right")
            }
            .keyboardShortcut(libraryShortcut("d"))
            Button { openEditor(for: nil) } label: {
                Label(settings.t("add_machine"), systemImage: "plus")
            }
            .keyboardShortcut(libraryShortcut("n"))
        }
    }

    /// The library's shortcuts only while no session covers it (iPhone, Duo): with a hardware keyboard,
    /// ⌘N or ⌘D typed into a session belongs to the remote machine.
    private func libraryShortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        openTerminal == nil && openScreen == nil ? KeyboardShortcut(key) : nil
    }

    // MARK: Actions

    private func machine(_ id: UUID?) -> Machine? {
        guard let id else { return nil }
        return machines.first { $0.id == id }
    }

    private func openEditor(for machine: Machine?, discovered: DiscoveredMachine? = nil) {
        guard onboarding == nil else { return }
        editorRequest = EditorRequest(model: MachineEditorModel(
            machine: machine, context: model.context, passwords: model.passwords,
            tester: app.tester, defaultSharedClipboard: settings.defaultSharedClipboard, discovered: discovered,
            publicConsents: model.publicConsents, ssh: model.ssh, sshTester: app.sshTester,
            keyPicker: AppPanels.keyFilePicker()
        ))
    }

    private func openDiscovery() {
        guard discoveryRequest == nil, editorRequest == nil, onboarding == nil else { return }
        discoveryRequest = DiscoveryRequest(model: app.makeDiscovery())
    }

    /// As on the Mac: dismissed without a button counts as Later; after the last page, Discovery opens.
    private func onboardingDismissed() {
        guard let model = presentedOnboarding else { return }
        presentedOnboarding = nil
        model.later()
        if model.opensDiscovery { openDiscovery() }
    }

    private func openPendingDiscovered() {
        guard let found = pendingDiscovered else { return }
        pendingDiscovered = nil
        openEditor(for: nil, discovered: found)
    }

    private var opensSessionWindows: Bool {
        MobileSessionWindow.opensWindows(supportsMultipleWindows: supportsMultipleWindows)
    }

    /// An SSH machine opens its terminal full screen (T10.4), the other kinds their remote screen (T10.5).
    /// The session starts (or the running one is kept) once, here, before its screen shows.
    private func connect(_ machine: Machine) {
        guard machine.canConnect else { return }
        if opensSessionWindows {
            // The session starts (or the running one is kept) here; its window only shows it, and
            // opening the same id again brings that window forward.
            let started = machine.kindValue == .ssh
                ? sessions.terminal(for: machine.id) != nil
                : sessions.session(for: machine.id) != nil
            if started { openWindow(id: MobileSessionWindow.id, value: machine.id) }
            return
        }
        if machine.kindValue == .ssh {
            guard let terminal = sessions.terminal(for: machine.id) else { return }
            openTerminal = OpenTerminal(id: machine.id, terminal: terminal)
        } else {
            guard let session = sessions.session(for: machine.id) else { return }
            openScreen = OpenScreen(id: machine.id, session: session)
        }
    }

    /// Disconnect: the screen goes, then the session ends (`SessionManager.close`).
    private func closeTerminal(_ machineID: UUID) {
        openTerminal = nil
        sessions.close(machineID)
    }

    private func closeSession(_ machineID: UUID) {
        openScreen = nil
        sessions.close(machineID)
    }

    /// The machine a demo mode connects at launch: one session at a time on iOS.
    private var demoSessionMachineName: String? {
        #if DEBUG
        if LibraryDemo.showsSSH { return LibraryDemo.sshMachineName }
        if LibraryDemo.showsPublicAddress { return LibraryDemo.publicMachineName }
        if LibraryDemo.opensSessions { return LibraryDemo.sessionMachineNames.first }
        #endif
        return nil
    }

    private func status(of machine: Machine) -> StatusPresentation {
        reachability.presentation(machineID: machine.id, isWatched: machine.isWatched)
    }

    private func openFromNotification() {
        guard let request = notificationRouter.take(), let machine = machine(request.machineID) else { return }
        model.selection = machine.id
    }

    // MARK: Banner and alerts

    private func storeBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(settings.t("store_error_title")).font(.subheadline.weight(.semibold))
                Text(settings.t("store_banner")).font(.footnote)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.12))
        .accessibilityElement(children: .combine)
        .accessibilityHint(error)
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { model.deleteWarning != nil || model.deleteError != nil },
            set: { if !$0 { dismissAlerts() } }
        )
    }

    private var alertMessage: String {
        if let warning = model.deleteWarning { return settings.t("delete_keychain_warning", warning.description) }
        if let error = model.deleteError { return settings.t("delete_failed", error) }
        return ""
    }

    private func dismissAlerts() {
        model.deleteWarning = nil
        model.deleteError = nil
    }
}

/// The terminal screen's item: the machine and its session, resolved once by Connect (the screen never
/// starts a session itself).
struct OpenTerminal: Identifiable {
    let id: UUID
    let terminal: TerminalSessionModel
}

/// The screen session's item, resolved once by Connect like `OpenTerminal`.
struct OpenScreen: Identifiable {
    let id: UUID
    let session: SessionModel
}
