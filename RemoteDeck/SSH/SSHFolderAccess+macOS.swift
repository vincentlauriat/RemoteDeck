import AppKit
import Foundation

/// The security-scoped bookmark calls of `SSHFolderAccess`, injectable so the stale-bookmark refresh
/// and the capped read are tested without a real grant (the hosted tests never touch `~/.ssh`).
@MainActor
protocol SecurityScopedBookmarks {
    /// The URL the bookmark resolves to and whether it is stale; nil when it does not resolve.
    func resolve(_ bookmark: Data) -> (url: URL, isStale: Bool)?
    /// A read-only security-scoped bookmark of `url`; nil when it cannot be made.
    func makeBookmark(for url: URL) -> Data?
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

/// The system's calls (`URL(resolvingBookmarkData:…)`, `bookmarkData`, the security scope).
struct SystemSecurityScopedBookmarks: SecurityScopedBookmarks {
    func resolve(_ bookmark: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        return (url, isStale)
    }

    func makeBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                              includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func startAccessing(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    func stopAccessing(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}

/// The real folder access. The bookmark (UserDefaults `sshFolderBookmark`, per Mac, never synced) is
/// made with `securityScopeAllowOnlyReadAccess`, and the security scope is held only for the
/// duration of each read (or of the re-creation of a stale bookmark).
@MainActor
final class SSHFolderAccess: SSHFolderAccessing {
    static let bookmarkKey = "sshFolderBookmark"
    /// A read stops here (a private key is a few KiB, a big `known_hosts` a few hundred): anything
    /// larger is reported unreadable rather than read whole on the main actor at every attempt.
    nonisolated static let maxFileSize = 4 * 1024 * 1024

    private let defaults: UserDefaults
    private let bookmarks: any SecurityScopedBookmarks
    private(set) var lastRequestProblem: SSHFolderRequestProblem?

    init(defaults: UserDefaults = .standard, bookmarks: any SecurityScopedBookmarks = SystemSecurityScopedBookmarks()) {
        self.defaults = defaults
        self.bookmarks = bookmarks
    }

    var isGranted: Bool { grantedFolder() != nil }

    var accessLost: Bool { defaults.data(forKey: Self.bookmarkKey) != nil && !isGranted }

    /// The user's real `~/.ssh`: in the sandbox, `NSHomeDirectory()` is the app's container, so the
    /// home folder comes from the password database.
    nonisolated static var userSSHFolder: URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return URL(filePath: home, directoryHint: .isDirectory).appending(path: ".ssh", directoryHint: .isDirectory)
    }

    func requestAccess() async -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = Self.userSSHFolder
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        lastRequestProblem = nil
        guard response == .OK, let url = panel.url else { return isGranted }
        guard SSHFolderPath.isSSHFolder(url) else {
            lastRequestProblem = .notSSHFolder(url.lastPathComponent)
            return isGranted
        }
        guard let bookmark = bookmarks.makeBookmark(for: url) else {
            lastRequestProblem = .bookmarkFailed
            return isGranted
        }
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        return isGranted
    }

    func readFile(_ relativePath: String) throws -> String {
        guard SSHFolderPath.isValid(relativePath) else { throw SSHFolderError.invalidPath(relativePath) }
        guard let folder = grantedFolder() else { throw SSHFolderError.notGranted }
        let file = folder.appending(path: relativePath, directoryHint: .notDirectory)
        guard bookmarks.startAccessing(folder) else { throw SSHFolderError.notGranted }
        defer { bookmarks.stopAccessing(folder) }
        return try Self.readText(file, relativePath: relativePath)
    }

    /// The UTF-8 text of `file`, reading at most `limit` + 1 bytes (one bounded read, no size check
    /// then read): more than `limit` bytes, or not UTF-8, is unreadable.
    nonisolated static func readText(_ file: URL, relativePath: String,
                                     limit: Int = maxFileSize) throws(SSHFolderError) -> String {
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            data = try handle.read(upToCount: limit + 1) ?? Data()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw .fileMissing(relativePath)
        } catch {
            throw .unreadable(relativePath)
        }
        guard data.count <= limit, let text = String(data: data, encoding: .utf8) else {
            throw .unreadable(relativePath)
        }
        return text
    }

    func listFiles() throws -> [String] {
        guard let folder = grantedFolder() else { throw SSHFolderError.notGranted }
        guard bookmarks.startAccessing(folder) else { throw SSHFolderError.notGranted }
        defer { bookmarks.stopAccessing(folder) }
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                               options: [])
        } catch {
            throw SSHFolderError.unreadable(".")
        }
        // `isRegularFile` is false for a symbolic link, a socket (ControlMaster) or a folder.
        return urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.lastPathComponent)
            .sorted()
    }

    /// The bookmarked folder, or nil without a bookmark or when it no longer resolves (the user
    /// grants it again). A stale bookmark still resolves: per Apple's documentation of
    /// `URLByResolvingBookmarkData:options:relativeToURL:bookmarkDataIsStale:error:`, "your app
    /// should create a new bookmark using the returned URL and use it in place of any stored copies
    /// of the existing bookmark". It is re-created inside the security scope and stored; if that
    /// fails, the old one is kept (it resolved) and the next resolution tries again.
    private func grantedFolder() -> URL? {
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey),
              let (url, isStale) = bookmarks.resolve(bookmark) else { return nil }
        if isStale, bookmarks.startAccessing(url) {
            defer { bookmarks.stopAccessing(url) }
            if let fresh = bookmarks.makeBookmark(for: url) { defaults.set(fresh, forKey: Self.bookmarkKey) }
        }
        return url
    }
}

/// `NSOpenPanel` on `~/.ssh` (hidden files shown, one file). The sandbox grants read access to the
/// chosen file only.
struct OpenPanelKeyFilePicker: KeyFilePicking {
    func chooseKeyFile() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = SSHFolderAccess.userSSHFolder
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        return response == .OK ? panel.url : nil
    }
}

// MARK: - Panels of the app (macOS)

/// The macOS side of `AppPanels` (T10.2): the system panels and browser. The iOS app declares the same
/// members over UIKit.
extension AppPanels {
    /// `~/.ssh` through a security-scoped bookmark, granted once per Mac.
    static func userSSHFolderAccess() -> any SSHFolderAccessing { SSHFolderAccess() }
    static func systemKeyFilePicker() -> any KeyFilePicking { OpenPanelKeyFilePicker() }
    static func systemURLOpener() -> any URLOpening { WorkspaceURLOpener() }
    static func systemFileTransferPanels() -> any FileTransferPanels { SystemFileTransferPanels() }
}
