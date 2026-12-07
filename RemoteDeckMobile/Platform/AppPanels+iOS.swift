import UIKit

/// The iOS side of `AppPanels` (T10.2). There is no `~/.ssh` on iOS: keys come from iCloud Keychain or
/// a Files import. The document pickers and the in-app browser arrive with the terminal (T10.4).
extension AppPanels {
    static func userSSHFolderAccess() -> any SSHFolderAccessing { InMemorySSHFolderAccess() }
    static func systemKeyFilePicker() -> any KeyFilePicking { NoKeyFilePicker() }
    static func systemURLOpener() -> any URLOpening { ApplicationURLOpener() }
    static func systemFileTransferPanels() -> any FileTransferPanels { NoFileTransferPanels() }
}

/// `UIApplication.open`: Safari (a forward's page needs the in-app browser instead, T10.4).
struct ApplicationURLOpener: URLOpening {
    func open(_ url: URL) { UIApplication.shared.open(url) }
}
