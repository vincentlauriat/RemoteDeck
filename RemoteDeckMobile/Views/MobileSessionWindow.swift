import SwiftUI

/// One session per window on iPad (T10.8, design › Goals 6). The library's Connect starts the session in
/// `SessionManager` first, then opens this scene with the machine's id; the window only shows a session
/// that already runs, never starts one. A window restored by iPadOS at launch, or one whose session ended
/// elsewhere, finds none and closes. Closing the window (its close control, ⌘W, swiping it away) ends the
/// session, like Disconnect; a window the system only puts in the background keeps it.
struct MobileSessionWindow: View {
    static let id = "session"

    @Environment(SessionManager.self) private var sessions
    @Environment(\.dismissWindow) private var dismissWindow
    let machineID: UUID

    var body: some View {
        content
            .onChange(of: sessions.hasSession(machineID), initial: true) { _, live in
                if !live { dismissWindow() }
            }
            .onDisappear { sessions.close(machineID) }
    }

    @ViewBuilder
    private var content: some View {
        if let terminal = sessions.terminals[machineID] {
            MobileTerminalSessionView(terminal: terminal, machineID: machineID) { disconnect() }
        } else if let session = sessions.sessions[machineID] {
            MobileScreenSessionView(session: session, machineID: machineID) { disconnect() }
        } else {
            Color.black.ignoresSafeArea()
        }
    }

    /// Disconnect: the session ends, then its window goes.
    private func disconnect() {
        sessions.close(machineID)
        dismissWindow()
    }
}
