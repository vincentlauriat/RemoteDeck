import AppKit
import UniformTypeIdentifiers

/// NSSavePanel (the user-selected read-write sandbox entitlement), as a sheet on the key window (the
/// History window, whose Export… was clicked) when there is one, then an atomic write.
struct SavePanelExporter: HistoryExporting {
    func chooseDestination(suggestedName: String) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        return await withCheckedContinuation { continuation in
            let done = { (response: NSApplication.ModalResponse) in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: done)
            } else {
                panel.begin(completionHandler: done)
            }
        }
    }

    func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }
}
