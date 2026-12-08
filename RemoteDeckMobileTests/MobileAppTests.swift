import Testing
import SwiftUI
import SwiftData
import GhosttyEngine
@testable import RemoteDeckMobile

/// The iOS app's own seams (T10.3). The shared models keep their tests in the macOS RemoteDeckTests;
/// these check what differs on iOS. Hosted in the app, unsigned (CODE_SIGNING_ALLOWED=NO): in memory,
/// never the user's store, Keychain or network.
@MainActor
struct MobileAppTests {
    @Test func signedInfoValueIsYesOnly() {
        #expect(CloudSyncEntitlement.isSigned(infoValue: "YES"))
        #expect(CloudSyncEntitlement.isSigned(infoValue: "yes"))
        #expect(!CloudSyncEntitlement.isSigned(infoValue: "NO"))
        #expect(!CloudSyncEntitlement.isSigned(infoValue: nil))
        #expect(!CloudSyncEntitlement.isSigned(infoValue: "$(CODE_SIGNING_ALLOWED)"))
        #expect(!CloudSyncEntitlement.isSigned(infoValue: true))   // a Bool is not what the build writes
    }

    @Test func compositionUnderTestsIsInMemoryWithSyncOff() {
        let app = AppComposition(systemPasteboard: { InMemoryPasteboard() })
        #expect(app.storeError == nil)
        let inMemory = app.container.configurations.allSatisfy { $0.isStoredInMemoryOnly }
        #expect(inMemory)
        #expect(!app.sync.isActive)
        #expect(app.onboardingLaunch.makeModel(settings: app.settings, authorizer: app.notificationAuthorizer) == nil)
    }

    @Test func terminalColorRoundTripsThroughSwiftUI() {
        let color = VTColor(r: 0x12, g: 0x80, b: 0xFE)
        #expect(VTColor(color: color.color) == color)
    }

    @Test func mobileStringsExistInBothLanguages() {
        for key in ["mobile_done", "screen_mode_trackpad", "screen_mode_direct", "screen_hide_keyboard",
                    "screen_reset_zoom"] + ScreenAccessoryKey.allCases.map(\.accessibilityKey) {
            #expect(Strings.table["fr"]?[key]?.isEmpty == false)
            #expect(Strings.table["en"]?[key]?.isEmpty == false)
        }
    }
}
