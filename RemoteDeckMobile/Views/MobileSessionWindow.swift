import SwiftUI

/// One session per window on iPad (T10.8, design › Goals 6). The library's Connect starts the session in
/// `SessionManager` first, then opens this scene with the machine's id; the window only shows a session
/// that already runs, never starts one. A window restored by iPadOS at launch finds none and says so, with
/// a way back to the library (dismissing it there could leave the app with no window at all). Closing the
/// window (its close control, ⌘W, swiping it away) ends the session it showed, like Disconnect; a window
/// the system only puts in the background keeps it.
struct MobileSessionWindow: View {
    static let id = "session"
    static let libraryID = "library"

    /// Sessions get their own window on iPad only. `supportsMultipleWindows` is not enough: the iPhone Duo
    /// reports it too (seen on the device, iOS 27), and there a session stays full screen so that a fold,
    /// the tabletop and the tent keep it (T10.7).
    static func opensWindows(supportsMultipleWindows: Bool,
                             idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom) -> Bool {
        supportsMultipleWindows && idiom == .pad
    }

    @Environment(SessionManager.self) private var sessions
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    let machineID: UUID?
    /// The session this window showed: a closing window never ends a newer session of the same machine
    /// (Disconnect, then Connect again while the old window is still going).
    /// Written once: a window never takes over a later session of the same machine.
    @State private var shown: ObjectIdentifier?
    /// Set when the window is going away (Disconnect, its session ended): it draws nothing more.
    @State private var closing = false

    var body: some View {
        content
            .onChange(of: liveInstance, initial: true) { _, live in
                if shown == nil, let live { shown = live; return }
                // Its session ended elsewhere (the machine deleted) or was replaced: the window goes.
                if let shown, live != shown, !closing {
                    closing = true
                    dismissWindow()
                }
            }
            .onDisappear { closeShownSession() }
    }

    @ViewBuilder
    private var content: some View {
        if closing || (shown != nil && liveInstance != shown) {
            Color.black.ignoresSafeArea()
        } else if let machineID, let terminal = sessions.terminals[machineID] {
            MobileTerminalSessionView(terminal: terminal, machineID: machineID) { disconnect() }
        } else if let machineID, let session = sessions.sessions[machineID] {
            MobileScreenSessionView(session: session, machineID: machineID) { disconnect() }
        } else {
            ended
        }
    }

    /// A restored window with no running session.
    private var ended: some View {
        ContentUnavailableView {
            Label(settings.t("mobile_session_ended"), systemImage: "display.trianglebadge.exclamationmark")
        } description: {
            Text(settings.t("mobile_session_ended_detail"))
        } actions: {
            Button(settings.t("mobile_open_library")) {
                openWindow(id: Self.libraryID)
                dismissWindow()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var liveInstance: ObjectIdentifier? {
        guard let machineID else { return nil }
        if let terminal = sessions.terminals[machineID] { return ObjectIdentifier(terminal) }
        if let session = sessions.sessions[machineID] { return ObjectIdentifier(session) }
        return nil
    }

    private func closeShownSession() {
        guard let machineID, let shown, liveInstance == shown else { return }
        sessions.close(machineID)
    }

    /// Disconnect: the session ends, then its window goes.
    private func disconnect() {
        closing = true
        if let machineID { sessions.close(machineID) }
        dismissWindow()
    }
}

/// The session scene's root: a session window on iPad, the library on iPhone and the Duo, which happens
/// only when iOS restores a session scene saved by an earlier build.
struct SessionSceneRoot<Library: View>: View {
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    let machineID: UUID?
    @ViewBuilder let library: () -> Library

    var body: some View {
        if MobileSessionWindow.opensWindows(supportsMultipleWindows: supportsMultipleWindows) {
            MobileSessionWindow(machineID: machineID)
        } else {
            library()
        }
    }
}
