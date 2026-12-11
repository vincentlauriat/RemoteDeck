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

@MainActor
@Suite struct DeviceWordingTests {
    /// On iOS a text about the device the app runs on reads "this device" (T10.9), in both languages.
    @Test func localDeviceStringsSayThisDevice() {
        let defaults = UserDefaults(suiteName: "DeviceWordingTests")!
        let settings = AppSettings(defaults: defaults, apiKeys: InMemoryAPIKeyStore())
        settings.languageRaw = AppLanguage.en.rawValue
        #expect(settings.t("sync_off").contains("this device"))
        #expect(settings.t("host_key_remembered") == "This choice is remembered for this machine on this device.")
        settings.languageRaw = AppLanguage.fr.rawValue
        #expect(settings.t("sync_off").contains("cet appareil"))
        #expect(!settings.t("public_sheet_note").contains("Mac"))
        defaults.removePersistentDomain(forName: "DeviceWordingTests")
    }

    /// Every `_ios` variant replaces a base key that exists, so a variant never shadows by accident.
    @Test func everyiOSVariantHasABaseKey() {
        let allowed: Set<String> = ["session_local_network_denied_ios"]
        for (key, _) in Strings.table["en"] ?? [:] where key.hasSuffix("_ios") && !allowed.contains(key) {
            #expect(Strings.table["en"]?[String(key.dropLast(4))] != nil, "\(key) has no base key")
        }
    }
}
