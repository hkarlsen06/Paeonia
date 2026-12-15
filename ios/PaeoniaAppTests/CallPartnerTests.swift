import Foundation
import LiveCommunicationKit
import Testing
@testable import PaeoniaApp

struct CallPartnerTests {
    private let robin = CallPartner(userID: UUID(), name: "Robin")

    @Test func theSystemShowsThePartnersName() {
        #expect(robin.handle.value == "Robin")
    }

    @Test func aCallBackFromRecentsCallsThePartnerByTheirCurrentName() async {
        #expect(await robin.answersCallBack(to: robin.handle.value, lastRing: nil))
        #expect(await robin.answersCallBack(to: robin.name, contactID: "", lastRing: nil))
        #expect(await !robin.answersCallBack(to: robin.name, contactID: "other", lastRing: nil))
    }

    @Test func aCallBackToAnotherNameNeedsConfirmation() async {
        #expect(await !robin.answersCallBack(to: "Paeonia", lastRing: nil))
        #expect(await !robin.answersCallBack(to: "Sam", lastRing: nil))
        #expect(await !robin.answersCallBack(to: robin.userID.uuidString.lowercased(), lastRing: nil))
        #expect(await !robin.answersCallBack(to: "", lastRing: nil))
    }

    @Test func aCallBackToThePartnersContactAddressCallsThem() async {
        let address = PartnerContact.address(for: robin.userID)
        #expect(await robin.answersCallBack(to: address, lastRing: nil))
        #expect(await robin.answersCallBack(to: address.uppercased(), lastRing: nil))
        #expect(await !robin.answersCallBack(to: PartnerContact.address(for: UUID()), lastRing: nil))
    }

    @Test func siriGetsOnlyTheCurrentPartnerReference() async {
        let handle = CallPartnerCache.intentHandle(for: robin.userID)
        #expect(!handle.contains(robin.name))
        #expect(await robin.answersCallBack(to: handle, lastRing: nil))
        #expect(await !robin.answersCallBack(to: handle, contactID: "other", lastRing: nil))
        #expect(await !robin.answersCallBack(to: CallPartnerCache.intentHandle(for: UUID()), lastRing: nil))
        let neutral = CallPartner(userID: robin.userID, name: CallPartner.neutralName)
        #expect(await !neutral.answersCallBack(to: CallPartner.neutralName, lastRing: neutral))
    }

    @Test func aCallBackToTheNameARingShowedCallsThePartnerBeforeTheStoreHearsOfIt() async {
        // A ring showed the new nickname the server sent, while the store still has the old name.
        let rung = CallPartner(userID: robin.userID, name: "Bunny")
        #expect(await robin.answersCallBack(to: "Bunny", lastRing: rung))
        #expect(await !robin.answersCallBack(to: "Sam", lastRing: rung))
        // A ring that named someone else, such as an earlier partner, calls nobody.
        let previous = CallPartner(userID: UUID(), name: "Bunny")
        #expect(await !robin.answersCallBack(to: "Bunny", lastRing: previous))
    }

    @Test func aRingPushCarriesTheNameThisPersonCallsTheCaller() {
        let callID = UUID()
        let callerID = UUID()
        var payload: [AnyHashable: Any] = [
            "type": "call",
            "call_id": callID.uuidString,
            "caller_user_id": callerID.uuidString,
            "caller_name": "Bunny",
            "ring_expires_at": "2026-10-10T12:00:45.000Z",
        ]
        let ring = IncomingRing(voipPayload: payload)
        #expect(ring?.callID == callID)
        #expect(ring?.callerUserID == callerID)
        #expect(ring?.callerName == "Bunny")

        // The server sends null when it knows no name, which reads as no name.
        payload["caller_name"] = NSNull()
        #expect(IncomingRing(voipPayload: payload)?.callerName == nil)
        payload["caller_name"] = "  "
        #expect(IncomingRing(voipPayload: payload)?.callerName == nil)
    }
}
