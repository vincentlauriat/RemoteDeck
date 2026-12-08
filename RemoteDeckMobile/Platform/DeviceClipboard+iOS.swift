import UIKit

/// Where "Copy Remote Clipboard" writes (T10.5b): the device's pasteboard, on a tap only. Reading goes the
/// other way through SwiftUI's `PasteButton`, which reads only when tapped and shows no paste prompt.
@MainActor
protocol DeviceClipboardWriting {
    func copy(_ text: String)
}

/// `UIPasteboard.general`, written only from a tap.
struct SystemDeviceClipboard: DeviceClipboardWriting {
    func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}

#if DEBUG
extension LibraryDemo {
    /// Demo modes never touch the user's clipboard: a line on stderr, without the text.
    struct DeviceClipboard: DeviceClipboardWriting {
        func copy(_ text: String) {
            FileHandle.standardError.write(Data("[LibraryDemo] copy remote clipboard: \(text.count) characters\n".utf8))
        }
    }

    /// What the demo's Paste button sends, in place of the user's clipboard.
    static let pastedText = "Hello from RemoteDeck"
}
#endif

extension AppPanels {
    static func deviceClipboard(demo: Bool = isDemo) -> any DeviceClipboardWriting {
        #if DEBUG
        if demo { return LibraryDemo.DeviceClipboard() }
        #endif
        return SystemDeviceClipboard()
    }
}
