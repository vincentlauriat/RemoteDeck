import Foundation

/// Why a file of the `~/.ssh` folder could not be read.
enum SSHFolderError: Error, Equatable {
    /// No folder grant on this Mac, or its bookmark no longer resolves.
    case notGranted
    /// The path would leave the folder (absolute, `~`, or a `..` component), or is empty.
    case invalidPath(String)
    case fileMissing(String)
    /// Exists but could not be read (permissions, not UTF-8).
    case unreadable(String)
}

/// Why the last `requestAccess` granted nothing (a Cancel in the panel is not a problem).
enum SSHFolderRequestProblem: Equatable, Sendable {
    /// The chosen folder is not named `.ssh` (its name, for the message).
    case notSSHFolder(String)
    /// The bookmark could not be made.
    case bookmarkFailed
}

/// Read-only access to the user's `~/.ssh` folder (TRD › Security › `~/.ssh`): granted once per Mac
/// through an open panel, kept as an app-scoped security-scoped bookmark. Nothing in the folder is
/// ever written: the API has no write, and the bookmark itself is read-only.
@MainActor
protocol SSHFolderAccessing: AnyObject {
    /// A grant exists and its bookmark resolves (a stale one is re-created from the URL it resolved
    /// to, and stays granted).
    var isGranted: Bool { get }
    /// A grant was made on this Mac but its bookmark no longer resolves: "~/.ssh access lost", as
    /// opposed to never granted. Never true while `isGranted`.
    var accessLost: Bool { get }
    /// Shows the open panel on `~/.ssh` (directories only); true once the folder is granted. Only a
    /// folder named `.ssh` is accepted.
    func requestAccess() async -> Bool
    /// Why the last `requestAccess` granted nothing; nil after a grant or a Cancel.
    var lastRequestProblem: SSHFolderRequestProblem? { get }
    /// The UTF-8 contents of a file of the folder (`id_ed25519`, `known_hosts`), at most
    /// `SSHFolderAccess.maxFileSize` bytes (larger: unreadable). Throws `SSHFolderError`.
    func readFile(_ relativePath: String) throws -> String
    /// The names of the regular files at the top of the folder (no contents read, no subfolder,
    /// sockets and links left out), for the Machine Editor's key picker. Throws `SSHFolderError`.
    func listFiles() throws -> [String]
}

/// Paths relative to `~/.ssh` (BackendSchema › Machine.sshKeyFileName): never absolute, never `~`,
/// no `..` component, so a read never leaves the granted folder.
enum SSHFolderPath {
    nonisolated static func isValid(_ relativePath: String) -> Bool {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.hasPrefix("~") else { return false }
        return !relativePath.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    /// A file of `~/.ssh` that may be a private key, by name only (the editor never reads a key
    /// to list it): not hidden, not a public key (`*.pub`), not `known_hosts*`, `config`,
    /// `authorized_keys*` or `environment`.
    nonisolated static func isKeyCandidate(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("."), !name.hasSuffix(".pub") else { return false }
        if name.hasPrefix("known_hosts") || name.hasPrefix("authorized_keys") { return false }
        return !["config", "environment", "rc"].contains(name)
    }

    /// The folder the user picked must be a `.ssh` folder: key file names are relative to it.
    nonisolated static func isSSHFolder(_ url: URL) -> Bool {
        url.standardizedFileURL.lastPathComponent == ".ssh"
    }
}

/// The hosted tests, the demo modes and an in-memory library: never a panel, never the user's
/// `~/.ssh`. Not granted unless built with files.
@MainActor
final class InMemorySSHFolderAccess: SSHFolderAccessing {
    private let files: [String: String]?

    /// `files` nil: no grant.
    init(files: [String: String]? = nil) {
        self.files = files
    }

    var isGranted: Bool { files != nil }
    var accessLost: Bool { false }
    var lastRequestProblem: SSHFolderRequestProblem? { nil }

    func requestAccess() async -> Bool { isGranted }

    func readFile(_ relativePath: String) throws -> String {
        guard SSHFolderPath.isValid(relativePath) else { throw SSHFolderError.invalidPath(relativePath) }
        guard let files else { throw SSHFolderError.notGranted }
        guard let text = files[relativePath] else { throw SSHFolderError.fileMissing(relativePath) }
        return text
    }

    func listFiles() throws -> [String] {
        guard let files else { throw SSHFolderError.notGranted }
        return files.keys.filter { !$0.contains("/") }.sorted()
    }
}

// MARK: - Key import

/// The open panel of the Machine Editor's "Import Key…": one file the user picks. Injectable, so the
/// hosted tests never show a panel.
@MainActor
protocol KeyFilePicking {
    /// The chosen file, nil on Cancel.
    func chooseKeyFile() async -> URL?
}

/// The default of models built without the app's picker: never a panel.
struct NoKeyFilePicker: KeyFilePicking {
    func chooseKeyFile() async -> URL? { nil }
}

// MARK: - Panels of the app

/// The panels SSH machines show (Import Key…, Upload File…, Download File…) and the browser a
/// forward opens: the real ones, except in a Debug `-LibraryDemo` mode, which never shows a real
/// panel nor opens a URL (`LibraryDemo.FileTransferPanels`, `LibraryDemo.URLOpener`, no key picker).
@MainActor
enum AppPanels {
    static var isDemo: Bool {
        #if DEBUG
        LibraryDemo.isEnabled
        #else
        false
        #endif
    }

    static func keyFilePicker(demo: Bool = isDemo) -> any KeyFilePicking {
        demo ? NoKeyFilePicker() : systemKeyFilePicker()
    }

    /// Open in Browser of a forward: the default browser, or in a demo mode a line on stderr.
    static func urlOpener(demo: Bool = isDemo) -> any URLOpening {
        #if DEBUG
        if demo { return LibraryDemo.URLOpener() }
        #endif
        return systemURLOpener()
    }

    static func fileTransferPanels(demo: Bool = isDemo) -> any FileTransferPanels {
        #if DEBUG
        if demo { return LibraryDemo.FileTransferPanels() }
        #endif
        return systemFileTransferPanels()
    }
}
