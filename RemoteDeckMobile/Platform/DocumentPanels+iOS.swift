import UIKit
import SafariServices
import UniformTypeIdentifiers

/// The view controller UIKit panels are presented on: the top of the foreground window's stack (above
/// the terminal's full-screen cover and any SwiftUI sheet on it).
@MainActor
enum PanelPresenter {
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

/// What a document picker answered.
enum DocumentPickerOutcome: Equatable {
    case picked([URL])
    case cancelled
    /// Never shown: another picker is up, or there was nothing to present it on.
    case notShown

    var urls: [URL] {
        if case .picked(let urls) = self { urls } else { [] }
    }
}

/// A document picker that tells its session when it goes away, whatever took it away: UIKit calls
/// neither delegate method when the sheet or cover under it is dismissed (the session dropped).
private final class AnsweringDocumentPicker: UIDocumentPickerViewController {
    var onDisappear: () -> Void = {}

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDisappear()
    }
}

/// One document picker shown at a time, answered through a continuation that is resumed exactly once:
/// on a pick, on Cancel, when the picker disappears without either, when it could not be presented, or
/// on `dismissCurrent` (the transfer was cancelled).
@MainActor
private final class DocumentPickerSession: NSObject, UIDocumentPickerDelegate {
    private var continuation: CheckedContinuation<DocumentPickerOutcome, Never>?
    private weak var picker: UIViewController?
    /// Keeps the session alive while its picker shows (the picker holds its delegate weakly).
    private static var current: DocumentPickerSession?

    static func run(_ picker: AnsweringDocumentPicker) async -> DocumentPickerOutcome {
        guard current == nil, let presenter = PanelPresenter.topViewController() else { return .notShown }
        let session = DocumentPickerSession()
        current = session
        session.picker = picker
        picker.delegate = session
        picker.onDisappear = { [weak session] in session?.finish(.cancelled) }
        return await withCheckedContinuation { continuation in
            session.continuation = continuation
            presenter.present(picker, animated: true)
            // `present` refuses silently (the presenter is busy): answer now.
            if picker.presentingViewController == nil { session.finish(.notShown) }
        }
    }

    /// Closes the picker on screen, if any; it answers Cancel.
    static func dismissCurrent() {
        guard let session = current else { return }
        session.picker?.dismiss(animated: true)
        session.finish(.cancelled)
    }

    private func finish(_ outcome: DocumentPickerOutcome) {
        guard let continuation else { return }
        self.continuation = nil
        if Self.current === self { Self.current = nil }
        continuation.resume(returning: outcome)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(.picked(urls))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(.cancelled) }
}

/// "Import Key…" on iOS: the Files picker. The file is opened in place (no copy of a private key is left
/// in the app's folders); the Machine Editor reads it inside `startAccessingSecurityScopedResource`.
struct DocumentKeyFilePicker: KeyFilePicking {
    @MainActor func chooseKeyFile() async -> URL? {
        let picker = AnsweringDocumentPicker(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = false
        return await DocumentPickerSession.run(picker).urls.first
    }
}

/// Upload and download on iOS (Design › Terminal on iOS › SFTP).
/// - Upload: the Files picker copies the chosen files into the app's temporary folder (asCopy: no
///   security scope to hold while SFTP reads them). The copies go when the transfer ends
///   (`transferEnded`), and at the next pick.
/// - Download: there is no save panel before the download; the file goes to a staging folder in the
///   app's temporary folder, then the export picker offers it, and the staging folder goes once the
///   picker is done (or at the next download, if the picker was dismissed with its sheet).
@MainActor
final class DocumentFileTransferPanels: FileTransferPanels {
    private let temporaryRoot: URL
    private var lastUploadCopies: [URL] = []
    private static let stagingPrefix = "RemoteDeck-export-"

    init(temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        self.temporaryRoot = temporaryRoot
    }

    func chooseFilesToUpload() async -> [URL] {
        removeLastUploadCopies()
        let picker = AnsweringDocumentPicker(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        let urls = await DocumentPickerSession.run(picker).urls
        lastUploadCopies = urls
        return urls
    }

    /// A remote file name usable as one path component (never `.`, `..`, a separator or empty).
    nonisolated static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":")
            && !name.contains("\0")
    }

    func chooseDownloadDestination(suggestedName: String) async -> URL? {
        guard Self.isSafeFileName(suggestedName) else { return nil }
        removeStagingFolders()
        let folder = temporaryRoot.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return folder.appendingPathComponent(suggestedName)
    }

    /// The transfer was cancelled or its tab closed: a picker still up goes (it answers Cancel).
    func cancelPanels() { DocumentPickerSession.dismissCurrent() }

    func transferEnded() { removeLastUploadCopies() }

    func downloadFinished(at destination: URL) {
        let folder = destination.deletingLastPathComponent()
        // Only ever a staging folder of ours, directly in the temporary root.
        guard isStagingFolder(folder) else { return }
        let picker = AnsweringDocumentPicker(forExporting: [destination], asCopy: true)
        Task {
            // Not shown (another picker was up): the file stays until the next download clears it.
            guard await DocumentPickerSession.run(picker) != .notShown else { return }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func isStagingFolder(_ folder: URL) -> Bool {
        folder.lastPathComponent.hasPrefix(Self.stagingPrefix)
            && folder.deletingLastPathComponent().standardizedFileURL.path == temporaryRoot.standardizedFileURL.path
    }

    private func removeLastUploadCopies() {
        for url in lastUploadCopies { try? FileManager.default.removeItem(at: url) }
        lastUploadCopies = []
    }

    /// Staging folders of earlier downloads whose export picker never answered.
    private func removeStagingFolders() {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(at: temporaryRoot, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix(Self.stagingPrefix) {
            try? manager.removeItem(at: item)
        }
    }
}

/// Open in Browser of a forward on iOS: an in-app `SFSafariViewController`, so RemoteDeck stays in the
/// foreground and its loopback listener keeps serving (Safari would send the app to the background,
/// where iOS suspends it). Anything that is not http(s) goes to the system.
struct InAppBrowserOpener: URLOpening {
    @MainActor func open(_ url: URL) {
        guard Self.opensInApp(url), let presenter = PanelPresenter.topViewController() else {
            UIApplication.shared.open(url)
            return
        }
        presenter.present(SFSafariViewController(url: url), animated: true)
    }

    /// `SFSafariViewController` takes only http and https URLs (anything else raises).
    nonisolated static func opensInApp(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
