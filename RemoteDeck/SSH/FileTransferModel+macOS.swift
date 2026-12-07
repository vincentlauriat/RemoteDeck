import AppKit

/// `NSOpenPanel` / `NSSavePanel` as their own windows (`begin`), never a sheet on the session
/// window, which may already carry the File Transfer Sheet. The sandbox grants the app the files
/// chosen (the saved one only: not its folder).
@MainActor
final class SystemFileTransferPanels: FileTransferPanels {
    /// The save panel showing, if any (non-modal: the tab can close under it).
    private var savePanel: NSSavePanel?

    func chooseFilesToUpload() async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        return response == .OK ? panel.urls : []
    }

    func chooseDownloadDestination(suggestedName: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        savePanel = panel
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        if savePanel === panel { savePanel = nil }
        return response == .OK ? panel.url : nil
    }

    func cancelPanels() {
        savePanel?.cancel(nil)
        savePanel = nil
    }
}
