import AppKit

/// The default browser (`NSWorkspace`).
struct WorkspaceURLOpener: URLOpening {
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
