import Foundation
import LiveCommunicationKit
import Testing
@testable import PaeoniaApp

struct CallPartnerTests {
    private let robin = CallPartner(userID: UUID(), name: "Robin")

    @Test func theSystemShowsThePartnersName() {
        #expect(robin.handle.value == "Robin")
    }

    @Test func aCallBackFromRecentsCallsThePartnerByTheirCurrentName() {
        #expect(robin.answersCallBack(to: robin.handle.value, lastRing: nil))
    }

    @Test func aCallBackToAnotherNameIsRefused() {
        #expect(!robin.answersCallBack(to: "Paeonia", lastRing: nil))
        #expect(!robin.answersCallBack(to: "Sam", lastRing: nil))
        #expect(!robin.answersCallBack(to: robin.userID.uuidString.lowercased(), lastRing: nil))
        #expect(!robin.answersCallBack(to: "", lastRing: nil))
    }

    @Test func aCallBackToThePartnersContactAddressCallsThem() {
        // Recents and the partner's card in Contacts hand back the card's address.
        #expect(robin.answersCallBack(to: PartnerContact.address(for: robin.userID), lastRing: nil))
        #expect(!robin.answersCallBack(to: PartnerContact.address(for: UUID()), lastRing: nil))
    }

    @Test func aCallBackToTheNameARingShowedCallsThePartnerBeforeTheStoreHearsOfIt() {
        // A ring showed the new nickname the server sent, while the store still has the old name.
        let rung = CallPartner(userID: robin.userID, name: "Bunny")
        #expect(robin.answersCallBack(to: "Bunny", lastRing: rung))
        #expect(!robin.answersCallBack(to: "Sam", lastRing: rung))
        // A ring that named someone else, such as an earlier partner, calls nobody.
        #expect(!robin.answersCallBack(to: "Bunny", lastRing: CallPartner(userID: UUID(), name: "Bunny")))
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
