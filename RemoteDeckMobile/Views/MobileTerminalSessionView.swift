import SwiftUI
import SwiftData
import RemoteDeckCore

/// Terminal tab on iOS (Design › Terminal on iOS): an SSH machine's shell, full screen. The overlay, the
/// banners, the Host Key and Passphrase sheets and the dimmed last output are those of the Mac's
/// `TerminalSessionView`. The Files menu opens the Mac's File Transfer Sheet (document pickers on iOS), and
/// a forward's page opens in the in-app browser. Closing (Disconnect, Close, a cancelled passphrase) dismisses this screen,
/// whose `onClose` runs `SessionManager.close`.
struct MobileTerminalSessionView: View {
    @Environment(\.openURL) private var openURL
    @Environment(AppSettings.self) private var settings
    @Environment(SessionManager.self) private var manager
    @Environment(\.colorScheme) private var colorScheme
    let terminal: TerminalSessionModel
    let machineID: UUID
    let onClose: () -> Void

    @State private var surface: GhosttyTerminalSurface?
    @State private var editorRequest: EditorRequest?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var hinge: HingeReading?
    @State private var screenSize: CGSize = .zero
    @State private var settled = SettledPosture()

    /// The posture the hinge reads now; `settled` applies it (entering the tent waits half a second).
    private var proposedPosture: FoldPosture {
        FoldPosture.posture(hinge: hinge, regularWidth: sizeClass == .regular, screen: screenSize,
                            wasTent: settled.posture == .tent)
    }

    /// iPhone Duo half open (Design › Foldable layout): the session above the hinge, the keyboard and the key
    /// row below it, no navigation bar.
    private var isTabletop: Bool { settled.posture == .tabletop }
    /// iPhone Duo folded into an A on its outer display: the session alone, to watch; no keyboard, no bars.
    private var isTent: Bool { settled.posture == .tent }

    private var appearance: TerminalAppearance {
        TerminalAppearance(theme: settings.terminalTheme(isDark: colorScheme == .dark),
                           fontFamily: settings.terminalFontFamily, fontSize: CGFloat(settings.terminalFontSize),
                           optionAsMeta: settings.terminalOptionAsMeta)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let geometry = TabletopGeometry(height: proxy.size.height, topInset: proxy.safeAreaInsets.top,
                                                bottomInset: proxy.safeAreaInsets.bottom)
                // One terminal in every posture: re-hosting its view would drop the keyboard.
                VStack(spacing: 0) {
                    sessionContent
                        .frame(height: isTabletop ? geometry.sessionHeight : proxy.size.height)
                    if isTabletop && !geometry.keyboardUp { tabletopPanel }
                    if isTabletop { Spacer(minLength: 0) }
                }
                #if DEBUG
                .overlay {
                    PostureProbeOverlay(window: proxy.size, insets: proxy.safeAreaInsets, hinge: hinge,
                                        screen: screenSize, posture: settled.posture,
                                        geometry: geometry, terminalView: surface?.view as? TerminalView)
                }
                #endif
                .overlay(alignment: .topLeading) {
                    if isTabletop, geometry.keyboardUp, let bar = (surface?.view as? TerminalView)?.inlineAccessoryBar {
                        InlineAccessoryBar(view: bar)
                            .frame(width: proxy.size.width, height: TerminalAccessoryBar.height)
                            .offset(y: geometry.barTop(barHeight: TerminalAccessoryBar.height))
                    }
                }
            }
            .background(Color(cgColor: appearance.theme.background.cgColor).ignoresSafeArea())
            .background {
                HingeObserver(onChange: { hinge = $0 }, onScreen: { screenSize = $0 })
            }
            .navigationTitle(terminal.target.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(isTabletop || isTent ? .hidden : .automatic, for: .navigationBar)
            .statusBarHidden(isTent)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(settings.t("session_disconnect"), role: .close) { onClose() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    filesMenu
                    if !terminal.target.portForwards.isEmpty { forwardsMenu }
                    Button {
                        _ = surface?.view.becomeFirstResponder()
                    } label: {
                        Label(settings.t("terminal_show_keyboard"), systemImage: "keyboard")
                    }
                }
            }
        }
        .onAppear(perform: attachSurface)
        .onChange(of: proposedPosture, initial: true) { _, posture in settled.propose(posture) }
        .onChange(of: settled.posture, initial: true) { old, posture in enterPosture(posture, from: old) }
        .onChange(of: appearance) { _, new in surface?.apply(new) }
        .onChange(of: terminal.phase) { _, phase in focusIfConnected(phase) }
        .sheet(item: $editorRequest) { request in
            MachineEditorView(model: request.model) { _ in terminal.connect() }
        }
        .modifier(SessionSheets(terminal: terminal, onClose: onClose))
    }

    /// The terminal, its overlays and its banners.
    private var sessionContent: some View {
        ZStack {
            if let surface {
                TerminalSurfaceRepresentable(surface: surface)
                    .accessibilityLabel(settings.t("terminal_accessibility_label"))
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            if terminal.overlay != nil {
                Color.black.opacity(0.6)
                    .contentShape(Rectangle())
                    .onTapGesture {}
            } else if terminal.phase != .connected {
                Color.black.opacity(0.35).allowsHitTesting(false)
            }
            if let overlay = terminal.overlay { connectingOverlay(overlay) }
        }
        .background(Color(cgColor: appearance.theme.background.cgColor))
        .safeAreaInset(edge: .top, spacing: 0) {
            if let failure = terminal.failure {
                banner(failure)
            } else if terminal.phase == .ended {
                endedBar
            }
        }
    }

    /// Tabletop with the keyboard down: the session's name and what the hidden navigation bar offered.
    private var tabletopPanel: some View {
        VStack(spacing: 12) {
            Text(terminal.target.name).font(.headline).lineLimit(1)
            HStack(spacing: 12) {
                Button(settings.t("session_disconnect"), systemImage: "xmark", action: onClose)
                    .buttonStyle(.bordered)
                filesMenu.buttonStyle(.bordered)
                if !terminal.target.portForwards.isEmpty { forwardsMenu.buttonStyle(.bordered) }
                Button(settings.t("terminal_show_keyboard"), systemImage: "keyboard") {
                    _ = surface?.view.becomeFirstResponder()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.top, TabletopGeometry.foldClearance * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
    }

    /// Entering tabletop: the key row moves onto the keys, and the keyboard rises once the layout is in place.
    /// Entering the tent: the keyboard goes down (it only watches); leaving it raises the keyboard again.
    private func enterPosture(_ posture: FoldPosture, from old: FoldPosture) {
        guard let view = surface?.view as? TerminalView else { return }
        view.usesInlineAccessory = posture == .tabletop
        if posture == .tent {
            _ = view.resignFirstResponder()
            return
        }
        guard terminal.phase == .connected, posture == .tabletop || old == .tent else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if !view.isFirstResponder, !isTent { _ = view.becomeFirstResponder() }
        }
    }

    /// Upload File… / Download File… (⌘U / ⇧⌘D on a hardware keyboard): only while the shell is up.
    private var filesMenu: some View {
        Menu {
            Button(settings.t("menu_upload_file"), systemImage: "square.and.arrow.up") {
                Task { await terminal.chooseFilesToUpload() }
            }
            .keyboardShortcut("u")
            Button(settings.t("menu_download_file"), systemImage: "square.and.arrow.down") {
                terminal.beginDownload()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        } label: {
            Label(settings.t("terminal_files_menu"), systemImage: "folder")
        }
        .disabled(!terminal.canTransferFiles)
    }

    /// The saved forwards and their state; Open in Browser shows the page in the in-app browser.
    private var forwardsMenu: some View {
        Menu {
            ForEach(terminal.target.portForwards) { forward in
                let state = terminal.forwardStates[forward.id] ?? .stopped
                Section(forward.displayTitle) {
                    Label(state.message(settings.t), systemImage: forwardSymbol(state))
                    Button(settings.t("forward_open_in_browser"), systemImage: "safari") {
                        terminal.openInBrowser(forward.id)
                    }
                    .disabled(!state.isActive)
                    if state.isFailed {
                        Button(settings.t("session_retry")) { terminal.retryForward(forward.id) }
                    }
                }
            }
        } label: {
            Label(settings.t("editor_section_forwards"), systemImage: "network")
        }
    }

    private func forwardSymbol(_ state: ForwardState) -> String {
        switch state {
        case .active: "checkmark.circle"
        case .starting: "circle.dotted"
        case .failed: "exclamationmark.triangle"
        case .stopped: "stop.circle"
        }
    }

    /// One engine adapter per terminal session, kept by the model (a screen shown again reuses it).
    private func attachSurface() {
        guard surface == nil else { return }
        let engine = (terminal.surface as? GhosttyTerminalSurface) ?? GhosttyTerminalSurface()
        engine.apply(appearance)
        engine.accessibilityLabel = settings.t("terminal_accessibility_label")
        engine.onFontSizeStep = { [settings] step in settings.stepTerminalFontSize(step) }
        if let view = engine.view as? TerminalView { view.localize = { [settings] in settings.t($0) } }
        terminal.separatorText = { [settings] in settings.t("terminal_reconnected_separator") }
        // Once per session: the panels keep the upload copies to remove.
        if terminal.fileTransferPanels is NoFileTransferPanels {
            terminal.fileTransferPanels = AppPanels.fileTransferPanels()
        }
        if terminal.surface !== engine { terminal.attach(engine) }
        surface = engine
        (engine.view as? TerminalView)?.usesInlineAccessory = isTabletop
        focusIfConnected(terminal.phase)
    }

    /// The terminal takes the keyboard once the shell is up (AppFlow: "Terminal shown and focused").
    private func focusIfConnected(_ phase: TerminalSessionModel.Phase) {
        guard phase == .connected, !isTent, let view = surface?.view else { return }
        Task { @MainActor in if !view.isFirstResponder { _ = view.becomeFirstResponder() } }
    }

    // MARK: Overlay and banners

    private func connectingOverlay(_ overlay: SessionModel.Overlay) -> some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large).tint(.white)
            Text(overlayText(overlay))
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            if overlay == .waitingForNetwork {
                Text(settings.t("session_waiting_network_detail"))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
            }
            Button(settings.t("cancel")) { onClose() }
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .padding(20)
    }

    private func overlayText(_ overlay: SessionModel.Overlay) -> String {
        switch overlay {
        case .connecting, .adaptingResolution: settings.t("session_connecting", terminal.target.name)
        case .reconnecting: settings.t("session_reconnecting", terminal.target.name)
        case .waitingForNetwork: settings.t("session_waiting_network")
        }
    }

    /// The Mac's banner, wrapped for a narrow screen. There is no `~/.ssh` on iOS: the "grant access"
    /// action becomes Retry (keys come from iCloud Keychain, or a Files import in the Machine Editor).
    private func banner(_ failure: TerminalFailure) -> some View {
        let lines = failure.message(settings.t).components(separatedBy: "\n")
        return HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(.red).frame(width: 3)
            Image(systemName: failure.isAuthentication ? "lock.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 6) {
                Text(lines.first ?? "")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack {
                    switch failure.action {
                    case .editCredentials:
                        Button(settings.t("session_edit_credentials")) { editCredentials() }
                    case .grantSSHFolder, .retry:
                        Button(settings.t("session_retry")) { terminal.connect() }
                    case .reconnect:
                        Button(settings.t("session_reconnect")) { terminal.connect() }
                    case .close:
                        Button(settings.t("terminal_close")) { onClose() }
                    case .openLocalNetworkSettings:
                        Button(settings.t(LocalNetworkSettings.buttonKey)) { openURL(LocalNetworkSettings.url) }
                        Button(settings.t("session_retry")) { terminal.connect() }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 8)
            Spacer(minLength: 0)
        }
        .padding(.trailing, 12)
        .background(.red.opacity(0.12))
        .background(.background)
    }

    private var endedBar: some View {
        HStack(spacing: 8) {
            Rectangle().fill(.secondary).frame(width: 3)
            Image(systemName: "terminal").foregroundStyle(.secondary)
            Text(settings.t("terminal_shell_ended"))
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button(settings.t("session_reconnect")) { terminal.connect() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.trailing, 12)
        .frame(minHeight: 40)
        .background(.background)
    }

    /// "Edit credentials" opens the Machine Editor; saving retries.
    private func editCredentials() {
        guard let machine = try? manager.context.fetch(FetchDescriptor<Machine>(
            predicate: #Predicate { $0.id == machineID })).first else { return }
        editorRequest = EditorRequest(model: MachineEditorModel(
            machine: machine, context: manager.context, passwords: manager.passwords,
            tester: manager.tester, defaultSharedClipboard: settings.defaultSharedClipboard,
            publicConsents: manager.publicConsents, ssh: manager.ssh, sshTester: manager.sshTester,
            keyPicker: AppPanels.keyFilePicker()))
    }
}

/// Hosts the engine adapter's view. The adapter (and its view) belong to the session model, so the
/// screen shown again gets the same view, with its scrollback.
private struct TerminalSurfaceRepresentable: UIViewRepresentable {
    let surface: GhosttyTerminalSurface

    func makeUIView(context: Context) -> UIView { surface.view }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// The tabletop key row, drawn by the layout.
/// A key row the layout places itself (tabletop): the terminal's and the screen session's.
struct InlineAccessoryBar: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// The Host Key, File Transfer and Passphrase sheets of a terminal screen.
private struct SessionSheets: ViewModifier {
    let terminal: TerminalSessionModel
    let onClose: () -> Void

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.sheet(isPresented: Binding(get: { terminal.hostKeyPrompt != nil }, set: { _ in })) {
                    if let prompt = terminal.hostKeyPrompt {
                        HostKeySheet(prompt: prompt, onTrust: { terminal.trustHostKey() },
                                     onCancel: { terminal.rejectHostKey() })
                            .interactiveDismissDisabled()
                    }
                }
            }
            .background {
                Color.clear.sheet(isPresented: Binding(get: { terminal.fileTransfer != nil }, set: { _ in })) {
                    if let transfer = terminal.fileTransfer {
                        FileTransferSheet(model: transfer, machineName: terminal.target.name,
                                          onEnd: { terminal.endFileTransfer() })
                            .presentationDetents([.medium, .large])
                            // Opaque, like the screen session's sheet: glass is unreadable over a dark terminal.
                            .presentationBackground(Color(uiColor: .systemBackground))
                    }
                }
            }
            .background {
                Color.clear.sheet(isPresented: Binding(get: { terminal.needsPassphrase }, set: { _ in })) {
                    PassphraseSheet(machineName: terminal.target.name, rejected: terminal.passphraseRejected,
                                    onConnect: { passphrase, remember in
                                        terminal.providePassphrase(passphrase, remember: remember)
                                    },
                                    onCancel: {
                                        terminal.cancelPassphrase()
                                        onClose()
                                    })
                        .interactiveDismissDisabled()
                }
            }
    }
}
