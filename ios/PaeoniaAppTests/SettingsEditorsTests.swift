import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// A save on You outlives the page: its message, and the edits when it failed.
@MainActor
struct SettingsEditorsTests {
    /// You closes with Back or a link. The page used to show the messages, so nobody was told.
    @Test func aSaveThatFailsWithYouClosedIsStillTold() async throws {
        let preferences = SettingsFakeNotificationPreferences()
        await preferences.setFailing(true)
        let settings = SettingsViewModel(preferences: preferences, authorization: SettingsFakePushAuthorization())
        let bannerCenter = PaeoniaBannerCenter()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: DeveloperPairedScenarioHost(scenario: .homeNoMap, settings: settings).environment(bannerCenter)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        #expect(await waitUntil { settings.isNotificationSettingsLoaded })

        await settings.setNotificationPreference(.messages, enabled: false)

        #expect(await waitUntil {
            bannerCenter.content?.title == String(localized: .settingsNotificationsSaveErrorTitle)
        })
        #expect(settings.notice == nil)
    }

    @Test func anotherAccountOrCoupleStartsWithoutEdits() {
        let me = UUID()
        let couple = UUID()
        for (user, otherCouple) in [(UUID(), couple), (me, UUID())] {
            let keeper = SettingsEditorsKeeper()
            keeper.editors(userID: me, coupleID: couple).profile.setName("Sam")
            #expect(keeper.editors(userID: me, coupleID: couple).profile.typedName == "Sam")
            #expect(keeper.editors(userID: user, coupleID: otherCouple).profile.typedName == nil)
        }
    }
}
