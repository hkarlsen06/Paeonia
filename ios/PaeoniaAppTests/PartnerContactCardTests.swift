import Contacts
import CryptoKit
import Foundation
@testable import PaeoniaApp
import Testing

final class PartnerContactCardTests {
    private let photo = Data([1, 2, 3])
    private let owner = UUID()
    private let key: SymmetricKey

    init() throws {
        key = try PartnerContactName.keychain(for: owner).forWriting()
    }

    deinit {
        try? PartnerContactName.keychain(for: owner).remove()
    }

    /// The card as Paeonia wrote it: the name Robin and `photo`.
    private var record: PartnerContact.Record {
        let partner = UUID()
        let proof = PartnerContactName("Robin", owner: owner, partner: partner, contactID: "card", key: key)
        return PartnerContact.Record(
            partnerUserID: partner, contactID: "card", ownsCard: true, nameProof: proof, photoKey: "photo",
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

    @Test(arguments: [true, false])
    func upgradingTheLinkDropsTheNameAndKeepsOwnership(_ createdByApp: Bool) throws {
        let partner = UUID()
        let saved = try JSONSerialization.data(withJSONObject: [
            "partnerUserID": partner.uuidString, "contactID": "card", "ownsCard": createdByApp,
            "name": "Robin", "photoKey": "photo", "photoDigest": try #require(PartnerContactCard.photoDigest(photo)),
        ] as [String: Any])
        let migrated = try #require(try PartnerContact.Record.migrated(saved, owner: owner))
        let protected = try JSONEncoder().encode(migrated)
        #expect(!protected.contains(Data("Robin".utf8)))
        #expect(try PartnerContact.Record.migrated(protected, owner: UUID()) == nil)
        let restored = try JSONDecoder().decode(PartnerContact.Record.self, from: protected)
        #expect(restored.ownsCard == createdByApp && restored.partnerUserID == partner && restored.contactID == "card")
        #expect(restored.matchesName("Robin") == createdByApp)
        #expect(restored.releasing().nameProof == nil)
        #expect(PartnerContactCard.isTakenOver(card(givenName: "Edited"), from: restored))
    }

    @Test func aComparisonCannotMoveToAnotherCardOrSurviveKeyLoss() throws {
        let linked = record
        let proof = try #require(linked.nameProof)
        #expect(!proof.matches("Robin", partner: UUID(), contactID: linked.contactID))
        #expect(!proof.matches("Robin", partner: linked.partnerUserID, contactID: "another-card"))
        #expect(!linked.matchesName("Rob"))
        #expect(linked.matchesName("Robin"))
        let chain = PartnerContactName.keychain(for: owner)
        try chain.remove()
        #expect(PartnerContactCard.isTakenOver(card(), from: linked))
        _ = try chain.forWriting()
        #expect(PartnerContactCard.isTakenOver(card(), from: linked))
    }

    @Test(arguments: [false, true])
    func unlinkingOrReleasingTheCardRevokesTheNameComparison(_ unlink: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let linked = record
        PartnerContact.store(linked, in: defaults)
        #expect(linked.matchesName("Robin"))
        PartnerContact.store(unlink ? nil : linked.releasing(), in: defaults)
        #expect(!linked.matchesName("Robin"))
        #expect(throws: (any Error).self) { try PartnerContactName.keychain(for: owner).read() }
    }

    @Test(arguments: [false, true])
    func aPurgeAsksAgainOnlySomeoneWhoHadACard(_ hadCard: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PartnerContact.Key.offerAnswered)
        if hadCard { PartnerContact.store(record, in: defaults) }
        PartnerContact.forgetOfferAnswer(in: defaults)
        #expect(defaults.bool(forKey: PartnerContact.Key.offerAnswered) == !hadCard)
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
