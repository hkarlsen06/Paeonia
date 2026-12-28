import Foundation
import Testing

@testable import PaeoniaApp

struct NotificationQuickActionPushTests {
    /// The missed call push as `endCall` sends it. A reply from it goes to the couple chat.
    @Test func missedCallTakesAReplyInTheCoupleChat() {
        let push = NotificationQuickActionPush(userInfo: [
            "type": "missed_call", "route": "chat", "couple_id": UUID().uuidString,
            "actor_user_id": UUID().uuidString, "thread_id": UUID().uuidString, "message_id": UUID().uuidString,
        ])
        #expect(push.takesReply)
        #expect(push.chatSubject == .couple)
        #expect(push.reactionTarget == nil)
    }

    /// Call back, Now and Call can be tapped weeks later, with another partner.
    @Test(arguments: [
        PaeoniaNotificationActionID.callBack, PaeoniaNotificationActionID.talkNow, PaeoniaNotificationActionID.call,
    ])
    func aCallFromAnAlertIsForTheCoupleTheAlertWasAbout(actionID: String) throws {
        let couple = UUID()
        let push = NotificationQuickActionPush(userInfo: ["type": "missed_call", "couple_id": couple.uuidString])
        let request = try #require(CallStartRequest(actionID: actionID, push: push, isVideo: true))
        #expect(request.isFor(coupleID: couple, partnerID: nil))
        #expect(!request.isFor(coupleID: UUID(), partnerID: nil))
        #expect(request.video == (actionID == PaeoniaNotificationActionID.callBack))

        let nobodys = NotificationQuickActionPush(userInfo: ["type": "missed_call"])
        #expect(CallStartRequest(actionID: actionID, push: nobodys, isVideo: true) == nil)
        #expect(CallStartRequest(actionID: PaeoniaNotificationActionID.talkTonight, push: push, isVideo: false) == nil)
    }
}
