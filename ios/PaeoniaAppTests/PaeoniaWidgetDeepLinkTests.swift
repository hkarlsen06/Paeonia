import Foundation
import Testing
@testable import PaeoniaApp

struct PaeoniaWidgetDeepLinkTests {
    @Test func drawingURLUsesWidgetDrawingRoute() {
        let url = PaeoniaWidgetDeepLink.drawingURL

        #expect(url.absoluteString == "paeonia://widget/drawing")
        #expect(PaeoniaWidgetDeepLink(url) == .drawing)
        #expect(PaeoniaDeepLink(url) == .widgetDrawing)
    }

    @Test func photoURLOpensThePhotoScreen() throws {
        let url = try #require(URL(string: "paeonia://widget/photo"))

        #expect(PaeoniaWidgetDeepLink(url) == .photo)
        #expect(PaeoniaDeepLink(url) == .widgetPhoto)
        #expect(PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://widget/photo"]) == .widgetPhoto)
    }

    @Test func rejectsNonWidgetURLs() throws {
        let joinURL = try #require(URL(string: "https://paeonia.no/join/01ABCD"))
        let authURL = try #require(URL(string: "paeonia://auth/callback"))
        let widgetRootURL = try #require(URL(string: "paeonia://widget"))

        #expect(PaeoniaWidgetDeepLink(joinURL) == nil)
        #expect(PaeoniaWidgetDeepLink(authURL) == nil)
        #expect(PaeoniaWidgetDeepLink(widgetRootURL) == nil)
        #expect(PaeoniaDeepLink(joinURL) == nil)
        #expect(PaeoniaDeepLink(authURL) == nil)
        #expect(PaeoniaDeepLink(widgetRootURL) == nil)
    }
}

struct PaeoniaDeepLinkTests {
    @Test func parsesDailyRevealURL() throws {
        let instanceID = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let coupleDayID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let url = try #require(URL(string: "paeonia://daily/reveal?instanceId=11111111-1111-1111-1111-111111111111&coupleDayId=22222222-2222-2222-2222-222222222222"))

        #expect(PaeoniaDeepLink(url) == .dailyReveal(instanceID: instanceID, coupleDayID: coupleDayID))
    }

    @Test func parsesDailyTodayURL() throws {
        let coupleDayID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let url = try #require(URL(string: "paeonia://daily/today?coupleDayId=22222222-2222-2222-2222-222222222222"))

        #expect(PaeoniaDeepLink(url) == .dailyToday(coupleDayID: coupleDayID))
    }

    @Test func parsesDailyChatURL() throws {
        let questionID = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let url = try #require(URL(string: "paeonia://daily/chat?questionId=11111111-1111-1111-1111-111111111111"))

        #expect(PaeoniaDeepLink(url) == .dailyChat(questionID: questionID))
    }

    @Test func notificationPayloadParsesDeeplink() throws {
        let instanceID = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let coupleDayID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let questionID = try #require(UUID(uuidString: "33333333-3333-3333-3333-333333333333"))

        #expect(
            PaeoniaDeepLink(notificationUserInfo: [
                "type": "partner_answered",
                "deeplink": "paeonia://daily/reveal?instanceId=\(instanceID.uuidString)&coupleDayId=\(coupleDayID.uuidString)",
            ]) == .dailyReveal(instanceID: instanceID, coupleDayID: coupleDayID)
        )
        #expect(
            PaeoniaDeepLink(notificationUserInfo: [
                "deeplink": "paeonia://daily/chat?questionId=\(questionID.uuidString)",
            ]) == .dailyChat(questionID: questionID)
        )
        #expect(
            PaeoniaDeepLink(notificationUserInfo: [
                "deeplink": "paeonia://daily/today?coupleDayId=\(coupleDayID.uuidString)",
            ]) == .dailyToday(coupleDayID: coupleDayID)
        )
        #expect(PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://widget/drawing"]) == .widgetDrawing)
        #expect(PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://memories"]) == .memories)
        #expect(PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://streak"]) == .streak)
        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://settings/subscription"]) == .subscription
        )
        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://settings/data-export"]) == .dataExport
        )
    }

    @Test func memoryAndStoryLinksCarryTheirIDAndTheConversationFlag() throws {
        let id = try #require(UUID(uuidString: "44444444-4444-4444-4444-444444444444"))

        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://memories/memory?memoryId=\(id.uuidString)"])
                == .memory(memoryID: id, showsComments: false)
        )
        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://memories/memory?memoryId=\(id.uuidString)&comments=1"])
                == .memory(memoryID: id, showsComments: true)
        )
        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://stories/story?storyId=\(id.uuidString)"])
                == .story(storyID: id, showsReplies: false)
        )
        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://stories/story?storyId=\(id.uuidString)&replies=1"])
                == .story(storyID: id, showsReplies: true)
        )
        // A link without an id is not a link to a memory, and the host alone still opens the tab.
        #expect(PaeoniaDeepLink(URL(string: "paeonia://memories/memory")!) == nil)
        #expect(PaeoniaDeepLink(URL(string: "paeonia://stories/story?storyId=nope")!) == nil)
        #expect(PaeoniaDeepLink(URL(string: "paeonia://memories")!) == .memories)
    }

    @Test func recapLinkCarriesTheAnniversaryDate() {
        #expect(
            PaeoniaDeepLink(notificationUserInfo: ["deeplink": "paeonia://recap/2026-11-11"])
                == .recap(anniversaryDate: "2026-11-11")
        )
        #expect(PaeoniaDeepLink(URL(string: "paeonia://recap")!) == nil)
        #expect(PaeoniaDeepLink(URL(string: "paeonia://recap/tomorrow")!) == nil)
    }

    @Test func callLinkParsesVoiceAndVideoWithoutExtraPath() throws {
        let voiceURL = try #require(URL(string: "paeonia://call"))
        let videoURL = try #require(URL(string: "paeonia://call?video=1"))
        let voiceFlagURL = try #require(URL(string: "paeonia://call?video=0"))
        let extraPathURL = try #require(URL(string: "paeonia://call/now"))

        #expect(PaeoniaDeepLink(voiceURL) == .call(video: false))
        #expect(PaeoniaDeepLink(videoURL) == .call(video: true))
        #expect(PaeoniaDeepLink(voiceFlagURL) == .call(video: false))
        #expect(PaeoniaDeepLink(extraPathURL) == nil)
    }

    @Test func gamesHostAloneOpensTheHub() throws {
        let hub = try #require(URL(string: "paeonia://games"))
        #expect(PaeoniaDeepLink(hub) == .gamesHub)
        let game = try #require(URL(string: "paeonia://games/\(GameKind.ludo.path)"))
        #expect(PaeoniaDeepLink(game) == .game(.ludo))
    }

    @Test func notificationPayloadWithoutUsableDeeplinkIsIgnored() {
        #expect(PaeoniaDeepLink(notificationUserInfo: ["type": "streak_reminder"]) == nil)
        #expect(PaeoniaDeepLink(notificationUserInfo: ["route": "memories"]) == nil)
        #expect(PaeoniaDeepLink(notificationUserInfo: ["deeplink": "https://example.com"]) == nil)
        #expect(PaeoniaDeepLink(notificationUserInfo: ["deeplink": ""]) == nil)
    }
}
