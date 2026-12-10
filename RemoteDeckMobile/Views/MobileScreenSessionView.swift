import SwiftUI
import SwiftData
import RemoteDeckCore
import RFBKit

/// A screen session on iOS (Design › Screen session on iOS): a Mac, VNC or computer use machine full
/// screen. The connecting overlay, the error banner and the "Unencrypted connection over the Internet"
/// sheet are the Mac's. The toolbar switches the touch mode (trackpad or direct), shows the keyboard and its
/// key row, and sets the scaling; a pinch zooms. Closing (Disconnect, Cancel) dismisses this screen, whose
/// `onClose` runs `SessionManager.close`.
struct MobileScreenSessionView: View {
    @Environment(\.openURL) private var openURL
    @Environment(AppSettings.self) private var settings
    @Environment(SessionManager.self) private var manager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    let session: SessionModel
    let machineID: UUID
    let onClose: () -> Void

    @State private var view: FramebufferUIView?
    @State private var mode: TouchInputController.Mode = .trackpad
    @State private var keyboardShown = false
    @State private var zoomed = false
    @State private var editorRequest: EditorRequest?
    private let deviceClipboard = AppPanels.deviceClipboard()
    @State private var hinge: HingeReading?
    @State private var screenSize: CGSize = .zero
    @State private var settled = SettledPosture()

    /// The posture the hinge reads now; `settled` applies it (entering the tent waits half a second).
    private var proposedPosture: FoldPosture {
        FoldPosture.posture(hinge: hinge, regularWidth: sizeClass == .regular, screen: screenSize,
                            wasTent: settled.posture == .tent)
    }

    /// iPhone Duo half open (Design › Foldable layout): the remote screen above the hinge; below it the
    /// session's controls, or the keyboard with the key row drawn on the keys.
    private var isTabletop: Bool { settled.posture == .tabletop }
    /// iPhone Duo folded into an A on its outer display: the remote screen alone, to watch.
    private var isTent: Bool { settled.posture == .tent }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let geometry = TabletopGeometry(height: proxy.size.height, topInset: proxy.safeAreaInsets.top,
                                                bottomInset: proxy.safeAreaInsets.bottom)
                // One framebuffer view in every posture: re-hosting it would drop the keyboard.
                VStack(spacing: 0) {
                    sessionContent
                        .frame(height: isTabletop ? geometry.sessionHeight : proxy.size.height)
                    if isTabletop && !geometry.keyboardUp { tabletopPanel }
                    if isTabletop { Spacer(minLength: 0) }
                }
                .overlay(alignment: .topLeading) {
                    if isTabletop, geometry.keyboardUp, keyboardShown, let bar = view?.inlineAccessoryBar {
                        InlineAccessoryBar(view: bar)
                            .frame(width: proxy.size.width, height: ScreenAccessoryBar.height)
                            .offset(y: geometry.barTop(barHeight: ScreenAccessoryBar.height))
                    }
                }
            }
            .background(.black)
            .background {
                HingeObserver(onChange: { hinge = $0 }, onScreen: { screenSize = $0 })
            }
            .navigationTitle(session.target.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(isTabletop || isTent ? .hidden : .automatic, for: .navigationBar)
            .statusBarHidden(isTent)
            .toolbar { toolbar }
        }
        .onChange(of: proposedPosture, initial: true) { _, posture in settled.propose(posture) }
        .onChange(of: settled.posture, initial: true) { _, posture in enterPosture(posture) }
        // The Mac's "key window": the clipboard bridge follows it. Here, this screen on show and the
        // app in the foreground.
        .onAppear { session.windowKeyChanged(scenePhase == .active) }
        .onChange(of: scenePhase) { _, phase in session.windowKeyChanged(phase == .active) }
        .onDisappear { session.windowKeyChanged(false) }
        .sheet(item: $editorRequest) { request in
            NavigationStack {
                MachineEditorView(model: request.model) { _ in session.connect() }
            }
        }
        // T5.3 H1: before any RFB byte of a first connection across the Internet.
        .sheet(isPresented: Binding(get: { session.publicAddressConsent != nil }, set: { _ in })) {
            publicAddressSheet
                .presentationDetents([.medium])
                // Opaque: a half-height sheet is glass, unreadable over a black remote screen (T10.9).
                .presentationBackground(Color(uiColor: .systemBackground))
                .interactiveDismissDisabled()
        }
    }

    /// The remote screen, its overlays and its banner.
    private var sessionContent: some View {
            ZStack {
                FramebufferUIViewRepresentable(
                    renderer: session.display?.renderer,
                    scalingMode: session.scalingMode,
                    modifierProfile: session.target.modifierProfile,
                    onInput: { [weak session] messages in session?.sendInput(messages) },
                    onCreate: { created in
                        Task { @MainActor in attach(created) }   // not during the view update
                    }
                )
                // The software keyboard covers the screen's bottom; the remote screen keeps its size.
                .ignoresSafeArea(isTabletop ? [] : .keyboard)
                .ignoresSafeArea(.container, edges: .bottom)
                if session.phase != .connected || session.overlay != nil {
                    // Takes the touches, so nothing reaches the remote before the first frame.
                    Color.black.opacity(session.overlay != nil ? 0.6 : 0.35)
                        .contentShape(Rectangle())
                        .onTapGesture {}
                }
                if let overlay = session.overlay { connectingOverlay(overlay) }
                if session.clipboardTooLarge { clipboardToast }
            }
            .background(.black)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let failure = session.failure { banner(failure) }
            }
    }

    /// Tabletop with the keyboard down: the session's name and what the hidden navigation bar offered.
    private var tabletopPanel: some View {
        VStack(spacing: 12) {
            Text(session.target.name).font(.headline).lineLimit(1)
            HStack(spacing: 12) {
                Button(settings.t("session_disconnect"), systemImage: "xmark", action: onClose)
                    .buttonStyle(.bordered)
                if zoomed {
                    Button(settings.t("screen_reset_zoom"), systemImage: "minus.magnifyingglass") { view?.resetZoom() }
                        .buttonStyle(.bordered)
                }
                displayMenu.buttonStyle(.bordered)
                keysMenu.buttonStyle(.bordered)
                if session.clipboardSharing { pasteButton.buttonStyle(.bordered) }
                clipboardMenu.buttonStyle(.bordered)
                keyboardButton.buttonStyle(.borderedProminent)
            }
            .labelStyle(.iconOnly)
        }
        .padding(.top, TabletopGeometry.foldClearance * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
    }

    /// Tabletop: the key row moves onto the keys. Tent: the software keyboard goes down (the hardware one
    /// still types).
    private func enterPosture(_ posture: FoldPosture) {
        view?.usesInlineAccessory = posture == .tabletop
        if posture == .tent { view?.showsSoftwareKeyboard = false }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(settings.t("session_disconnect"), role: .close) { onClose() }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if zoomed {
                Button { view?.resetZoom() } label: {
                    Label(settings.t("screen_reset_zoom"), systemImage: "minus.magnifyingglass")
                }
            }
            displayMenu
            keysMenu
            if session.clipboardSharing { pasteButton }
            clipboardMenu
            keyboardButton
        }
    }

    private var displayMenu: some View {
            Menu {
                Picker(settings.t("screen_touch_mode"), selection: modeBinding) {
                    Label(settings.t("screen_mode_trackpad"), systemImage: "rectangle.and.hand.point.up.left")
                        .tag(TouchInputController.Mode.trackpad)
                    Label(settings.t("screen_mode_direct"), systemImage: "hand.point.up.left")
                        .tag(TouchInputController.Mode.direct)
                }
                Picker(settings.t("screen_scaling"), selection: scalingBinding) {
                    Text(settings.t("scaling_fit")).tag(ScalingMode.fit)
                    Text(settings.t("scaling_actual")).tag(ScalingMode.actual)
                }
            } label: {
                Label(settings.t("screen_display_menu"), systemImage: mode == .trackpad
                      ? "rectangle.and.hand.point.up.left" : "hand.point.up.left")
            }
    }

    private var keyboardButton: some View {
        Button {
            view?.showsSoftwareKeyboard.toggle()
        } label: {
            Label(settings.t(keyboardShown ? "screen_hide_keyboard" : "terminal_show_keyboard"),
                  systemImage: keyboardShown ? "keyboard.chevron.compact.down" : "keyboard")
        }
        .disabled(session.phase != .connected || isTent)
    }

    /// Function keys, navigation keys and the chords iOS keeps for itself, sent to the remote.
    private var keysMenu: some View {
        Menu {
            Menu(settings.t("screen_keys_function")) {
                ForEach(ScreenKeyChord.functionKeys, id: \.self) { chord in
                    Button(chord.literalTitle ?? "") { send(chord) }
                }
            }
            ForEach(ScreenKeyChord.navigationKeys, id: \.self) { chord in
                Button(settings.t(chord.titleKey)) { send(chord) }
            }
            Divider()
            ForEach(ScreenKeyChord.systemChords(for: session.target.modifierProfile), id: \.self) { chord in
                Button(settings.t(chord.titleKey)) { send(chord) }
            }
        } label: {
            Label(settings.t("screen_keys_menu"), systemImage: "command")
        }
        .disabled(session.phase != .connected)
    }

    /// The menu may have taken the keyboard from the screen: it goes back for the keys that follow.
    private func send(_ chord: ScreenKeyChord) {
        view?.input.chord(chord)
        view?.startCapture()
    }

    /// Paste: the device's clipboard to the remote one, read only on this tap (no paste prompt).
    @ViewBuilder
    private var pasteButton: some View {
        if AppPanels.isDemo {
            Button {
                sendToRemote(Self.demoPastedText)
            } label: {
                Label(settings.t("screen_paste_to_remote"), systemImage: "doc.on.clipboard")
            }
            .disabled(session.phase != .connected)
        } else {
            PasteButton(payloadType: String.self) { strings in
                let text = strings.joined(separator: "\n")
                Task { @MainActor in sendToRemote(text) }
            }
            .labelStyle(.iconOnly)
            .disabled(session.phase != .connected)
        }
    }

    /// Shared Clipboard for this session (the Mac's toolbar toggle), and the remote clipboard copied to the
    /// device on a tap.
    private var clipboardMenu: some View {
        Menu {
            Toggle(settings.t("session_clipboard"), isOn: Binding(
                get: { session.clipboardSharing },
                set: { session.setClipboardSharingFromToolbar($0) }))
            if session.clipboardSharing {
                if let text = session.remoteClipboardText {
                    Button(settings.t("screen_copy_remote_clipboard"), systemImage: "doc.on.doc") {
                        deviceClipboard.copy(text)
                    }
                } else {
                    Text(settings.t("screen_remote_clipboard_empty"))
                }
            }
        } label: {
            Label(settings.t("screen_clipboard_menu"), systemImage: session.clipboardSharing
                  ? "list.clipboard.fill" : "list.clipboard")
        }
    }

    private func sendToRemote(_ text: String) {
        session.sendClipboard(text)
    }

    private static var demoPastedText: String {
        #if DEBUG
        LibraryDemo.pastedText
        #else
        ""
        #endif
    }

    private var clipboardToast: some View {
        VStack {
            Spacer()
            Text(settings.t("session_clipboard_too_large"))
                .font(.callout.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 24)
        }
        .allowsHitTesting(false)
    }

    private var modeBinding: Binding<TouchInputController.Mode> {
        Binding(get: { mode }, set: { new in
            mode = new
            view?.input.mode = new
        })
    }

    private var scalingBinding: Binding<ScalingMode> {
        Binding(get: { session.scalingMode }, set: { session.scalingMode = $0 })
    }

    /// The session talks to this view (`SessionSurface`); input goes to `SessionModel.sendInput`.
    private func attach(_ created: FramebufferUIView) {
        view = created
        session.surface = created
        created.localize = { [settings] in settings.t($0) }
        created.input.mode = mode
        created.onZoomChange = { zoom in zoomed = zoom > 1 }
        created.onSoftwareKeyboardChange = { shown in keyboardShown = shown }
        created.usesInlineAccessory = isTabletop
        created.onCaptureChange = { [weak session] capturing in
            session?.inputStateChanged(capturing: capturing, systemShortcutsAvailable: false)
        }
        if session.phase == .connected { created.startCapture() }
    }

    // MARK: Overlay, banner, sheet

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
        case .connecting: settings.t("session_connecting", session.target.name)
        case .adaptingResolution: settings.t("session_adapting_resolution")
        case .reconnecting: settings.t("session_reconnecting", session.target.name)
        case .waitingForNetwork: settings.t("session_waiting_network")
        }
    }

    private func banner(_ failure: SessionFailure) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(.red).frame(width: 3)
            Image(systemName: failure.isAuthentication ? "lock.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 6) {
                Text(failure.message(settings.t))
                    .font(.subheadline.weight(.semibold))
                Group {
                    switch failure.action {
                    case .editCredentials:
                        Button(settings.t("session_edit_credentials")) { editCredentials() }
                    case .retry:
                        Button(settings.t("session_retry")) { session.connect() }
                    case .reconnect:
                        Button(settings.t("session_reconnect")) { session.connect() }
                    case .openLocalNetworkSettings:
                        Button(settings.t(LocalNetworkSettings.buttonKey)) { openURL(LocalNetworkSettings.url) }
                        Button(settings.t("session_retry")) { session.connect() }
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

    /// "Unencrypted connection over the Internet": Connect anyway is remembered for this machine on this
    /// device; Cancel closes the screen.
    private var publicAddressSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(settings.t("public_sheet_title"), systemImage: "exclamationmark.shield.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(settings.t("public_sheet_body", session.publicAddressConsent ?? session.target.host))
                .fixedSize(horizontal: false, vertical: true)
            Text(settings.t("public_sheet_note_device"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(settings.t("cancel"), role: .cancel) {
                    session.declinePublicInternet()
                    onClose()
                }
                Button(settings.t("public_connect_anyway")) { session.connectOverPublicInternet() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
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

/// SwiftUI wrapper for `FramebufferUIView`.
struct FramebufferUIViewRepresentable: UIViewRepresentable {
    let renderer: FramebufferRenderer?
    var scalingMode: ScalingMode
    var modifierProfile: ModifierProfile = .appleRemoteDesktop
    var onInput: (([ClientMessage]) -> Void)?
    var onCreate: ((FramebufferUIView) -> Void)?

    func makeUIView(context: Context) -> FramebufferUIView {
        let view = FramebufferUIView(frame: .zero)
        updateUIView(view, context: context)
        onCreate?(view)
        return view
    }

    static func dismantleUIView(_ view: FramebufferUIView, coordinator: ()) {
        view.tearDownInput()
    }

    func updateUIView(_ view: FramebufferUIView, context: Context) {
        view.renderer = renderer
        view.scalingMode = scalingMode
        view.input.profile = modifierProfile
        view.input.onInput = onInput
    }
}
