import AppKit
import RemoteDeckCore

// The macOS side of the remote resolution: the viewport read from the screen and the ⌘Q delay.
// Everything else (`RemoteResolution.swift`, `SSHRemoteDisplayAdjuster`) is platform-free.

extension ClientViewport {
    /// The size a zoomed session window has (design › Viewport): the visible frame of the screen
    /// the new window opens on (the one with the key window, else the first), minus the session
    /// toolbar, with that screen's backing scale.
    @MainActor
    static func sessionWindowOnCurrentScreen() -> ClientViewport? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let frame = screen.visibleFrame
        return ClientViewport(width: frame.width, height: max(frame.height - sessionToolbarHeight, 0),
                              backingScale: screen.backingScaleFactor)
    }
}

/// The app delegate, for `applicationShouldTerminate` only: ⌘Q with a restore due waits for the
/// restores (at most `RemoteResolutionCoordinator.quitBudget`) before quitting.
final class RemoteDeckAppDelegate: NSObject, NSApplicationDelegate {
    /// The restores to run before quitting, nil when none is due (set by the app at launch).
    @MainActor static var restoresBeforeQuit: (@MainActor () -> Task<Void, Never>?)?

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let restoring = Self.restoresBeforeQuit?() else { return .terminateNow }
        Task { @MainActor in
            await restoring.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
