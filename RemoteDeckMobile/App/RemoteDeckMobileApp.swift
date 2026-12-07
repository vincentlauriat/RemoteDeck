import SwiftUI

/// The iOS / iPadOS app (Step 10). T10.2 only builds the shared models for iOS; the library,
/// sessions and settings screens arrive in T10.3 and later.
@main
struct RemoteDeckMobileApp: App {
    var body: some Scene {
        WindowGroup {
            ContentUnavailableView("RemoteDeck", systemImage: "display",
                                   description: Text(verbatim: "iOS build in progress (Step 10)."))
        }
    }
}
