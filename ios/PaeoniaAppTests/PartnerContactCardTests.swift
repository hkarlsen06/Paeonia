import Contacts
@testable import PaeoniaApp
import Testing

struct PartnerContactCardTests {
    private func card(givenName: String = "Robin") -> CNMutableContact {
        let contact = CNMutableContact()
        contact.givenName = givenName
        return contact
    }

    @Test func aCardThatStillShowsWhatPaeoniaWroteStaysPaeonias() {
        #expect(!PartnerContactCard.isTakenOver(card(), from: "Robin"))
    }

    @Test func aCardThePersonMadeTheirsStopsFollowingTheNickname() {
        // Renamed in Contacts.
        #expect(PartnerContactCard.isTakenOver(card(givenName: "Robin Sofie"), from: "Robin"))
        // Merged with the person's own card, which brings a last name and a phone number.
        let merged = card()
        merged.familyName = "Kristensen"
        #expect(PartnerContactCard.isTakenOver(merged, from: "Robin"))
        let withNumber = card()
        let number = CNPhoneNumber(stringValue: "12345678")
        withNumber.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: number)]
        #expect(PartnerContactCard.isTakenOver(withNumber, from: "Robin"))
    }
}
