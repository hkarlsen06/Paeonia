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
}
