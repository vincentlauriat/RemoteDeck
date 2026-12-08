import UIKit

/// The iOS side of `AppPanels`. There is no `~/.ssh` on iOS: keys come from iCloud Keychain or a Files
/// import (`DocumentKeyFilePicker`); transfers go through the document pickers
/// (`DocumentFileTransferPanels`); a forward's page opens in the in-app browser (`InAppBrowserOpener`).
extension AppPanels {
    static func userSSHFolderAccess() -> any SSHFolderAccessing { InMemorySSHFolderAccess() }
    static func systemKeyFilePicker() -> any KeyFilePicking { DocumentKeyFilePicker() }
    static func systemURLOpener() -> any URLOpening { InAppBrowserOpener() }
    static func systemFileTransferPanels() -> any FileTransferPanels { DocumentFileTransferPanels() }
}
