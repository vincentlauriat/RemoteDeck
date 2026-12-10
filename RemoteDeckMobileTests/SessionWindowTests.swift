import Testing
import UIKit
@testable import RemoteDeckMobile

@MainActor
@Suite struct SessionWindowTests {
    /// The iPhone Duo reports `supportsMultipleWindows` like an iPad, but keeps its sessions full screen.
    @Test func onlyAniPadOpensSessionWindows() {
        #expect(MobileSessionWindow.opensWindows(supportsMultipleWindows: true, idiom: .pad))
        #expect(!MobileSessionWindow.opensWindows(supportsMultipleWindows: true, idiom: .phone))
        #expect(!MobileSessionWindow.opensWindows(supportsMultipleWindows: false, idiom: .pad))
    }
}
