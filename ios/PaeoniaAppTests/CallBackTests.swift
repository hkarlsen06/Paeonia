import Foundation
import Intents
import Testing
@testable import PaeoniaApp

struct CallBackTests {
    private func intent(
        calling name: String, capability: INCallCapability, contactID: String? = nil
    ) -> INStartCallIntent {
        let person = INPerson(
            personHandle: INPersonHandle(value: name, type: .unknown), nameComponents: nil, displayName: name,
            image: nil, contactIdentifier: contactID, customIdentifier: nil)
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

    @Test func aCallFromContactsKeepsTheCardAlongsideTheAddress() throws {
        let call = try #require(CallBack(
            activityType: "INStartCallIntent",
            intent: intent(calling: "robin@example.com", capability: .audioCall, contactID: "card")))
        #expect(call.contactID == "card")
        #expect(call.handle == "robin@example.com")
    }

    @MainActor
    @Test func anUnknownCallBackWaitsForATapEvenWhenACallCanRejoin() async throws {
        let center = CallCenter(engine: DeveloperCallEngine())
        let overlay = CallOverlayModel(
            center: center, participants: DailyChallengeParticipants(partnerDisplayName: "Robin"),
            presence: PartnerPresenceModel(gateway: UnavailablePartnerPresenceGateway()))
        let starter = CallStarter(center: center)
        starter.overlay = overlay
        let requests = CallStartRequests()
        let robin = CallPartner(userID: UUID(), name: "Robin")
        for video in [false, true] {
            center.callToRejoin = video ? CallToRejoin(wasOnThisDevice: false) : nil
            let source = CallStartRequest.Source.recents(handle: video ? nil : "Sam", contactID: nil)
            requests.leave(CallStartRequest(video: video, source: source))
            let request = try #require(requests.take())
            starter.hold(request)
            await starter.start(request, partnerName: robin.name) { robin }
            #expect(overlay.readyToCall == CallReadyPrompt(video: video))
            #expect(center.session == nil)
            #expect(!starter.holds(request))
            overlay.dismissReadyToCall()
        }
    }

    @MainActor
    @Test func onlyARecognizedCallBackMayAnswerWithVideo() async throws {
        let center = DeveloperAnsweringCallEngine.center(partner: .answers, recordCall: { _ in })
        center.session = CallSession(id: UUID(), direction: .incoming, phase: .ringing, ringsInApp: true)
        let starter = CallStarter(center: center)
        let requests = CallStartRequests()
        let robin = CallPartner(userID: UUID(), name: "Robin")
        for name in ["Sam", robin.name] {
            requests.leave(CallStartRequest(video: true, source: .recents(handle: name, contactID: nil)))
            let request = try #require(requests.take())
            starter.hold(request)
            await starter.start(request, partnerName: robin.name) { robin }
            let session = try #require(center.session)
            #expect(session.phase == (name == robin.name ? .connecting : .ringing))
            #expect(session.camera.isOn == (name == robin.name))
        }
    }

    /// A Home Screen shortcut, an alert or a saved shortcut can outlast the relationship it was made in.
    @MainActor
    @Test func anOldWayToCallAFormerPartnerCallsNobodyAndAMatchingOneCallsAtOnce() async throws {
        let (couple, robin) = (UUID(), CallPartner(userID: UUID(), name: "Robin"))
        for callee in [CallStartRequest.Callee.couple(couple), .partner(robin.userID)] {
            for isFormer in [true, false] {
                let center = DeveloperAnsweringCallEngine.center(partner: .answers, recordCall: { _ in })
                let starter = CallStarter(center: center)
                let requests = CallStartRequests()
                requests.leave(CallStartRequest(video: false, source: .quickAction, callee: callee))
                let request = try #require(requests.take())
                let isHeld = starter.hold(
                    request, coupleID: isFormer ? UUID() : couple, partnerID: isFormer ? UUID() : robin.userID)
                await starter.start(request, partnerName: robin.name) { robin }
                #expect(isHeld != isFormer)
                // The call starts a moment after the request, so a former partner's gets the time to.
                if isFormer {
                    try await Task.sleep(for: .milliseconds(200))
                    #expect(center.session == nil)
                } else {
                    #expect(await waitUntil { center.session != nil })
                }
            }
        }
    }

    /// The person can have another partner since, while this phone still shows the former one. Without an
    /// answer from the server, nobody is called either.
    @MainActor
    @Test(arguments: [false, true])
    func theServerMustNameTheSameCoupleBeforeAnyoneRings(isOffline: Bool) async throws {
        let engine = CallEngine(system: CallQuietService())
        let center = CallCenter(engine: engine)
        engine.center = center
        engine.currentCoupleID = {
            if isOffline { throw URLError(.notConnectedToInternet) }
            return UUID()
        }
        let callID = UUID()
        let run = CallRun(
            machine: CallMachine.outgoing(callID: callID, deviceID: UUID(), ringDeadline: .now + 50).0,
            conversationID: callID)
        run.coupleID = UUID()
        engine.run = run
        center.session = CallSession(id: callID, direction: .outgoing, phase: .ringing)

        let isPlaced = await withCheckedContinuation { answer in
            engine.handle(CallSystemRequest(
                action: .start, conversationID: callID,
                fulfill: { answer.resume(returning: true) }, fail: { answer.resume(returning: false) }))
        }
        #expect(!isPlaced)
        #expect(run.isFinished)
        // A former partner's call goes without a word. A lost connection says so.
        #expect((center.session == nil) != isOffline)
    }

    @MainActor
    @Test func aSavedShortcutKeepsTheFormerPartnerItNames() async throws {
        let former = UUID()
        let entity = try await CallPartnerEntityQuery().entities(for: [former]).first
        let request = entity.request(video: false)
        #expect(request.isFor(coupleID: nil, partnerID: former))
        #expect(!request.isFor(coupleID: nil, partnerID: UUID()))
        let anyone: CallPartnerEntity? = nil
        #expect(anyone.request(video: true).isFor(coupleID: nil, partnerID: UUID()))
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
