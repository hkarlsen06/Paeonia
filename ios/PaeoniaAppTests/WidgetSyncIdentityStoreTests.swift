import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetSyncIdentityStoreTests {
    @Test func clearRemovesIdentity() {
        let store = makeStore()
        store.save(
            WidgetSyncIdentity(currentUserID: UUID(), currentDisplayName: "Me", partnerDisplayName: "Partner")
        )

        store.clear()
        let loaded = store.load()

        #expect(loaded.currentUserID == nil)
        #expect(loaded.currentDisplayName == nil)
        #expect(loaded.partnerDisplayName == nil)
    }

    @Test func displayNamesDoNotSurviveTheSignedInProcess() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let marker = "PRIVATE-WIDGET-IDENTITY-412"
        defaults.set(marker, forKey: "paeonia.widgetSync.currentDisplayName")
        defaults.set(marker, forKey: "paeonia.widgetSync.partnerDisplayName")
        let store = WidgetSyncIdentityStore(defaults: defaults)
        let user = UUID()
        store.save(WidgetSyncIdentity(currentUserID: user, currentDisplayName: marker, partnerDisplayName: marker))
        #expect(store.load().partnerDisplayName == marker)
        #expect(!String(describing: defaults.persistentDomain(forName: name)).contains(marker))
        let reopened = WidgetSyncIdentityStore(defaults: defaults).load()
        #expect(reopened.currentUserID == user)
        #expect(reopened.partnerDisplayName == nil)
        #expect(reopened.currentDisplayName == nil)
    }

    private func makeStore() -> WidgetSyncIdentityStore {
        WidgetSyncIdentityStore(defaults: UserDefaults(suiteName: UUID().uuidString) ?? .standard)
    }
}
