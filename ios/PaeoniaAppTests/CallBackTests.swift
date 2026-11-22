import Foundation
import Intents
import Testing
@testable import PaeoniaApp

struct CallBackTests {
    private func intent(calling name: String, capability: INCallCapability) -> INStartCallIntent {
        let person = INPerson(
            personHandle: INPersonHandle(value: name, type: .unknown), nameComponents: nil, displayName: name,
            image: nil, contactIdentifier: nil, customIdentifier: nil)
        return INStartCallIntent(
            callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown, destinationType: .normal,
            contacts: [person], callCapability: capability)
    }

    @Test func recentsOlderVoiceActivityAsksForAVoiceCallToTheNameShown() {
        // iOS 27 opened Paeonia from Recents with this type, which the app ignored.
        let callBack = CallBack(
            activityType: "INStartAudioCallIntent", intent: intent(calling: "Robin", capability: .unknown))
        #expect(callBack == CallBack(
            activityType: "INStartCallIntent", intent: intent(calling: "Robin", capability: .audioCall)))
        #expect(callBack?.handle == "Robin")
        #expect(callBack?.video == false)
    }

    @Test func recentsOlderVideoActivityAsksForAVideoCall() {
        let callBack = CallBack(
            activityType: "INStartVideoCallIntent", intent: intent(calling: "Robin", capability: .unknown))
        #expect(callBack?.handle == "Robin")
        #expect(callBack?.video == true)
    }

    @Test func theCallIntentSaysItselfWhetherTheCallIsVideo() {
        #expect(CallBack(
            activityType: "INStartCallIntent", intent: intent(calling: "Robin", capability: .videoCall))?.video == true)
    }

    @Test func anActivityWithoutAnIntentNamesNobody() {
        #expect(CallBack(activityType: "INStartCallIntent", intent: nil)?.handle == nil)
    }

    @Test func anotherActivityAsksForNoCall() {
        #expect(CallBack(
            activityType: "INSendMessageIntent", intent: intent(calling: "Robin", capability: .audioCall)) == nil)
        #expect(CallBack(activityType: NSUserActivityTypeBrowsingWeb, intent: nil) == nil)
    }
}
