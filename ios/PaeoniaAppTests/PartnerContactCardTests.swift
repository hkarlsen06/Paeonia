import Contacts
import Foundation
@testable import PaeoniaApp
import Testing

struct PartnerContactCardTests {
    private let photo = Data([1, 2, 3])

    /// The card as Paeonia wrote it: the name Robin and `photo`.
    private var record: PartnerContact.Record {
        PartnerContact.Record(
            partnerUserID: UUID(), contactID: "card", ownsCard: true, name: "Robin", photoKey: "photo",
            photoDigest: PartnerContactCard.photoDigest(photo))
    }

    private func card(givenName: String = "Robin") -> CNMutableContact {
        let contact = CNMutableContact()
        contact.givenName = givenName
        contact.imageData = photo
        return contact
    }

    @Test func aCallFromTheLinkedCardCanUseItsOtherEmail() async {
        let linked = record
        let partner = linked.partnerUserID
        let personal = "robin@example.com"
        let addresses = [personal, PartnerContact.address(for: partner)]
        #expect(await linked.matchesCallBack(userID: partner, contactID: linked.contactID, handle: personal) { _ in
            addresses
        })
        #expect(await !linked.matchesCallBack(userID: partner, contactID: linked.contactID, handle: personal) { _ in
            [personal]
        })
        #expect(await linked.matchesCallBack(userID: partner, contactID: nil, handle: personal.uppercased()) { id in
            id == linked.contactID ? addresses : []
        })
        #expect(await !linked.matchesCallBack(userID: partner, contactID: "other", handle: personal) { _ in addresses })
        #expect(await !linked.matchesCallBack(userID: partner, contactID: nil, handle: personal) { _ in [personal] })
        #expect(await !linked.matchesCallBack(userID: partner, contactID: nil, handle: "other@example.com") { _ in
            addresses
        })
    }

    @Test func aCardOrRecentCallForAPreviousPartnerDoesNotMatch() async {
        let linked = record
        let other = UUID()
        #expect(await !linked.matchesCallBack(userID: other, contactID: linked.contactID, handle: nil))
        #expect(await !linked.matchesCallBack(
            userID: linked.partnerUserID, contactID: linked.contactID, handle: PartnerContact.address(for: other)))
    }

    @Test func aCardThatStillShowsWhatPaeoniaWroteStaysPaeonias() {
        #expect(!PartnerContactCard.isTakenOver(card(), from: record))
    }

    @Test func aCardThePersonMadeTheirsStopsFollowingTheNicknameAndIsNeverDeleted() {
        // Renamed in Contacts.
        #expect(PartnerContactCard.isTakenOver(card(givenName: "Robin Sofie"), from: record))
        // A photo the person chose.
        let newPhoto = card()
        newPhoto.imageData = Data([9, 9, 9])
        #expect(PartnerContactCard.isTakenOver(newPhoto, from: record))
        // Merged with the person's own card, which brings a last name and a phone number.
        let merged = card()
        merged.familyName = "Kristensen"
        #expect(PartnerContactCard.isTakenOver(merged, from: record))
        let withNumber = card()
        let number = CNPhoneNumber(stringValue: "12345678")
        withNumber.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: number)]
        #expect(PartnerContactCard.isTakenOver(withNumber, from: record))
        // Any other field the person added, such as a real email address or a birthday.
        let withEmail = card()
        withEmail.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "robin@example.com" as NSString)]
        #expect(PartnerContactCard.isTakenOver(withEmail, from: record))
        let withBirthday = card()
        withBirthday.birthday = DateComponents(month: 5, day: 17)
        #expect(PartnerContactCard.isTakenOver(withBirthday, from: record))
        let withPhoneticName = card()
        withPhoneticName.phoneticGivenName = "Robbin"
        #expect(PartnerContactCard.isTakenOver(withPhoneticName, from: record))
    }
}
