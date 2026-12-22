import Contacts
import Foundation
import OSLog
import UIKit

/// The partner in Contacts, which the person adds from the You tab or after a call (`docs/features/calling.md`,
/// "Partner in Contacts"). Paeonia either makes a card with the partner's name and Paeonia photo,
/// or adds its rows to the card the person already has for them, which keeps that card's own name
/// and photo (`PartnerContactCard`). While the card exists, calls name the partner by the address
/// on it, `address(for:)`, which no mail server answers for (`CallPartner.handle`), so iOS finds
/// the card and shows its photo and name on the Lock Screen and in Recents. The card's call
/// buttons may hand back another email address on that card.
///
/// iOS finds a card for an email handle by its email address only, and Recents finds one for no
/// other handle, so the address is an email address, and the call system lists email handles,
/// because the card's call buttons send it as one.
///
/// `sync` writes a new nickname or photo to a card Paeonia made, and forgets a card the person
/// deleted or took the address off. Turning it off, leaving, signing out and deleting the account
/// delete a card Paeonia made and take Paeonia's rows off the person's own. A lapsed subscription
/// leaves both.
@MainActor
@Observable
final class PartnerContact {
    static let shared = PartnerContact()

    /// The partner the card is for, as the app last wrote it.
    nonisolated struct Record: Codable, Equatable, Sendable {
        let partnerUserID: UUID
        let contactID: String
        /// Whether Paeonia made the card. Paeonia changes only its own rows on the person's card.
        let ownsCard: Bool
        var nameProof: PartnerContactName?
        /// Which photo a card Paeonia made has, so a new one is written once.
        let photoKey: String
        /// A fingerprint of the photo Paeonia wrote, so a photo the person set shows the card is theirs.
        let photoDigest: String?

        /// The same card, which the person has made theirs, so Paeonia keeps to its rows on it.
        func releasing(to contactID: String? = nil) -> Record {
            Record(
                partnerUserID: partnerUserID, contactID: contactID ?? self.contactID, ownsCard: false, nameProof: nil,
                photoKey: photoKey, photoDigest: photoDigest)
        }

        /// The link can outlive the Paeonia address until the app next checks Contacts.
        /// With no card identifier, the same card must also hold the email iOS sent.
        func matchesCallBack(
            userID: UUID, contactID: String?, handle: String?,
            emailAddresses: (String) async -> [String] = PartnerContactCard.emailAddresses
        ) async -> Bool {
            guard partnerUserID == userID else { return false }
            let address = PartnerContact.address(for: userID)
            if let handle, handle.lowercased().hasSuffix(PartnerContact.addressSuffix) {
                return handle.caseInsensitiveCompare(address) == .orderedSame
            }
            let hasID = contactID?.isEmpty == false
            guard hasID ? contactID == self.contactID : handle?.contains("@") == true else { return false }
            let addresses = await emailAddresses(self.contactID)
            guard addresses.contains(where: { $0.caseInsensitiveCompare(address) == .orderedSame }) else {
                return false
            }
            if hasID { return true }
            guard let handle else { return false }
            return addresses.contains { $0.caseInsensitiveCompare(handle) == .orderedSame }
        }
    }

    /// The partner as the card shows them.
    nonisolated struct Partner: Equatable, Sendable {
        let userID: UUID
        let name: String
        let photoAssetID: UUID?

        fileprivate var photoKey: String {
            photoAssetID?.uuidString ?? "none"
        }
    }

    nonisolated enum LinkResult: Equatable, Sendable {
        case linked
        /// iOS does not let Paeonia add contacts.
        case noAccess
        /// iOS lets no app change the card the person picked.
        case protectedCard
        case failed
    }

    nonisolated enum Key {
        fileprivate static let record = "paeonia.partnerContact.record"
        static let offerAnswered = "paeonia.partnerContact.offerAnswered"
    }

    /// The photo key of a card made before the partner's photo was on this phone, which no
    /// partner's key matches, so the next sync writes the photo.
    private nonisolated static let pendingPhoto = "pending"
    /// Long enough for the ended screen and the system call UI to leave, as for the Siri question.
    private static let offerDelay: Duration = .seconds(2.5)

    private(set) var record: Record? = PartnerContact.storedRecord()
    /// Counts privacy purges, so a card made while one ran is removed again.
    private var forgetGeneration = 0
    /// True when the question after a call should show. The tabs present it.
    var offerIsDue = false

    var isLinked: Bool { record != nil }

    // MARK: The address calls use

    private nonisolated static let addressSuffix = "@call.paeonia.no"

    /// The partner's address on the card and in calls. Only this phone compares it, against the
    /// partner it knows, so the first part of their id is enough and keeps the card short.
    nonisolated static func address(for userID: UUID) -> String {
        userID.uuidString.prefix(8).lowercased() + addressSuffix
    }

    /// The partner whose card exists, for a call reported on any thread, a locked phone included.
    nonisolated static func linkedPartnerID() -> UUID? {
        storedRecord()?.partnerUserID
    }

    static func matchesCallBack(userID: UUID, contactID: String?, handle: String?) async -> Bool {
        guard let record = shared.record,
              await record.matchesCallBack(userID: userID, contactID: contactID, handle: handle)
        else { return false }
        return shared.record?.partnerUserID == userID && shared.record?.contactID == record.contactID
    }

    // MARK: Adding, following and removing the card

    /// Makes a card for the partner, after asking iOS for Contacts the first time.
    func link(_ partner: Partner) async -> LinkResult {
        guard let identity = try? PaeoniaEncryption.shared.requireIdentity(),
              identity.partnerID == partner.userID else { return .failed }
        let generation = forgetGeneration
        guard await PartnerContactCard.requestAccess() else { return .noAccess }
        guard await unlink() else { return .failed }
        let photo = await Self.photo(for: partner)
        let keychain = PartnerContactName.keychain(for: identity.userID)
        guard let key = try? keychain.forWriting() else { return .failed }
        guard let contactID = await PartnerContactCard.make(name: partner.name, photo: photo, for: partner.userID)
        else {
            try? keychain.remove()
            return .failed
        }
        let proof = PartnerContactName(
            partner.name, owner: identity.userID, partner: partner.userID, contactID: contactID, key: key
        )
        let photoKey = photo == nil && partner.photoAssetID != nil ? Self.pendingPhoto : partner.photoKey
        return await keep(
            Record(
                partnerUserID: partner.userID, contactID: contactID, ownsCard: true, nameProof: proof,
                photoKey: photoKey, photoDigest: PartnerContactCard.photoDigest(photo)),
            madeIn: generation)
    }

    /// Adds Paeonia's rows to the card the person picked for the partner. iOS has already let the
    /// app see it, through the picker.
    func link(_ partner: Partner, toCard contactID: String) async -> LinkResult {
        let generation = forgetGeneration
        guard await unlink() else { return .failed }
        switch await PartnerContactCard.addRows(for: partner.userID, toCard: contactID) {
        case .added: break
        case .protected: return .protectedCard
        case .failed: return .failed
        }
        return await keep(
            Record(
                partnerUserID: partner.userID, contactID: contactID, ownsCard: false, nameProof: nil,
                photoKey: partner.photoKey, photoDigest: nil),
            madeIn: generation)
    }

    /// Saves the record, unless the privacy purge ran while the card was being made, in which
    /// case the card must not stay.
    private func keep(_ record: Record, madeIn generation: Int) async -> LinkResult {
        guard generation == forgetGeneration else {
            await PartnerContactCard.remove(record)
            if let owner = record.nameProof?.owner { try? PartnerContactName.keychain(for: owner).remove() }
            return .failed
        }
        save(record)
        PartnerContactCard.log.notice("added the partner to Contacts, own card=\(!record.ownsCard)")
        return .linked
    }

    /// Brings the card in line with the partner. Follows a card the person merged, forgets one
    /// they deleted, and removes one made for an earlier partner. While iOS lets the app read no
    /// contacts, the card may still exist, so the record stays and leaving can still remove the
    /// card once access is back.
    func sync(_ partner: Partner) async {
        guard let record, PartnerContactCard.accessIsGranted else { return }
        guard record.partnerUserID == partner.userID else {
            await unlink()
            return
        }
        let contact: CNMutableContact
        switch await PartnerContactCard.lookUp(record.contactID) {
        case .unreadable:
            return
        case .found(let found) where PartnerContactCard.hasRows(for: partner.userID, on: found):
            contact = found
        case .found, .missing:
            await follow(record)
            return
        }
        guard record.ownsCard, let proof = record.nameProof,
              let identity = try? PaeoniaEncryption.shared.requireIdentity(),
              identity.userID == proof.owner, identity.partnerID == partner.userID else { return }
        guard !PartnerContactCard.isTakenOver(contact, from: record) else {
            PartnerContactCard.log.notice("the person made the partner's contact theirs, so Paeonia keeps to its rows")
            save(record.releasing())
            return
        }
        guard !record.matchesName(partner.name) || record.photoKey != partner.photoKey else { return }
        await write(partner, over: record)
    }

    /// Writes a new nickname or photo to a card Paeonia made.
    private func write(_ partner: Partner, over record: Record) async {
        let change = await Self.photoChange(from: record, to: partner)
        guard self.record == record, let owner = record.nameProof?.owner,
              let key = try? PartnerContactName.keychain(for: owner).read() else { return }
        let proof = PartnerContactName(
            partner.name, owner: owner, partner: partner.userID, contactID: record.contactID, key: key
        )
        switch await PartnerContactCard.update(record, name: partner.name, photo: change) {
        case .updated: break
        case .takenOver:
            save(record.releasing())
            return
        case .failed: return
        }
        // A photo that is not on this phone yet keeps the old key, so the next sync tries again.
        let (photoKey, photoDigest) = switch change {
        case .keep: (record.photoKey, record.photoDigest)
        case .set(let data): (partner.photoKey, PartnerContactCard.photoDigest(data))
        case .remove: (partner.photoKey, String?.none)
        }
        save(Record(
            partnerUserID: partner.userID, contactID: record.contactID, ownsCard: true, nameProof: proof,
            photoKey: photoKey, photoDigest: photoDigest))
        PartnerContactCard.log.notice("updated the partner's contact")
    }

    /// Follows the address to the card that has it now, which a merge in Contacts leaves. The person
    /// merged it into their own, so Paeonia keeps to its rows there. Without such a card, the person
    /// deleted the card or took the address off it. Paeonia then takes its other row off too, and
    /// calls show the name again.
    private func follow(_ record: Record) async {
        switch await PartnerContactCard.card(withAddressOf: record.partnerUserID) {
        case .failed:
            return
        case .found(let merged) where merged != record.contactID:
            PartnerContactCard.log.notice("the partner's contact was merged into another, which Paeonia follows")
            save(record.releasing(to: merged))
            return
        case .found, .none:
            break
        }
        guard await PartnerContactCard.remove(record.releasing()) else { return }
        PartnerContactCard.log.notice("the partner's contact is gone, so calls show the name again")
        save(nil)
    }

    /// What the card's photo needs. A photo that is not on this phone yet stays as it is.
    private static func photoChange(
        from record: Record, to partner: Partner
    ) async -> PartnerContactCard.PhotoChange {
        guard record.photoKey != partner.photoKey else { return .keep }
        guard partner.photoAssetID != nil else { return .remove }
        return await photo(for: partner).map(PartnerContactCard.PhotoChange.set) ?? .keep
    }

    /// Removes the card, or Paeonia's rows on the person's card. One iOS would not change keeps
    /// its record, so it can be tried again.
    @discardableResult
    func unlink() async -> Bool {
        guard let record else { return true }
        guard await PartnerContactCard.remove(record) else { return false }
        save(nil)
        return true
    }

    /// For the privacy purge, which runs off the main actor: removes the card and the record, and
    /// stops a card that is being made from staying (`keep`).
    nonisolated static func forget() async {
        await MainActor.run { shared.forgetGeneration += 1 }
        forgetOfferAnswer(in: .standard)
        guard let record = storedRecord(), await PartnerContactCard.remove(record) else { return }
        await MainActor.run { shared.save(nil) }
    }

    /// A purge that removes the person's card lets the question come back, so they can add it again.
    /// "Not now" stays, because a purge also runs on every sign-out. Call it before the record goes.
    nonisolated static func forgetOfferAnswer(in defaults: UserDefaults) {
        guard storedRecord(in: defaults) != nil else { return }
        defaults.removeObject(forKey: Key.offerAnswered)
    }

    // MARK: The question after a call

    /// Offers the card once, after a call that went, when the person has not added it or said no.
    /// Whether it will offer after this call, so Siri's question waits for a later call.
    @discardableResult
    func offerAfterCall() -> Bool {
        guard !isLinked, !UserDefaults.standard.bool(forKey: Key.offerAnswered) else { return false }
        let interaction = AppInteraction.generation
        Task {
            try? await Task.sleep(for: Self.offerDelay)
            guard interaction == AppInteraction.generation, UIApplication.shared.applicationState == .active,
                  !isLinked, !UserDefaults.standard.bool(forKey: Key.offerAnswered) else { return }
            offerIsDue = true
        }
        return true
    }

    /// Takes down a question that is due when the tabs it shows over go away.
    static func withdrawOffer() {
        shared.offerIsDue = false
    }

    /// Either answer is final for the question after a call. The You tab still has the switch.
    func answerOffer() {
        UserDefaults.standard.set(true, forKey: Key.offerAnswered)
        offerIsDue = false
    }

    // MARK: The photo

    /// The partner's photo at a size a full-screen call can show, or the small copy that
    /// notifications use when the full one is not on this phone.
    @concurrent
    private nonisolated static func photo(for partner: Partner) async -> Data? {
        guard partner.photoAssetID != nil else { return nil }
        if let data = await ProfilePhotoImageProviderFactory.shared?.profilePhotoData(
            for: partner.photoAssetID, ownerID: partner.userID
        ),
           let image = await MemoryImageDecoding.downsample(data, maxPixelSize: 1_024) {
            return image.jpegData(compressionQuality: 0.9)
        }
        return PaeoniaAppGroup.partnerAvatarData()
    }
}

extension PartnerContact {
    private nonisolated static func storedRecord(in defaults: UserDefaults = .standard) -> Record? {
        guard let data = defaults.data(forKey: Key.record) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func save(_ record: Record?) {
        Self.store(record, in: .standard)
        self.record = record
    }

    nonisolated static func store(_ record: Record?, in defaults: UserDefaults) {
        let oldOwner = storedRecord(in: defaults)?.nameProof?.owner
        if let record, let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: Key.record)
        } else {
            defaults.removeObject(forKey: Key.record)
        }
        if let oldOwner, oldOwner != record?.nameProof?.owner {
            try? PartnerContactName.keychain(for: oldOwner).remove()
        }
    }

    /// Old builds kept the last name they wrote to Contacts in app defaults.
    /// Leave the selected card, the user's changes and the prompt choice untouched.
    static func protectLinkedName(owner: UUID) throws {
        guard let data = UserDefaults.standard.data(forKey: Key.record) else { return }
        do {
            if let replacement = try Record.migrated(data, owner: owner) { shared.save(replacement) }
        } catch is DecodingError {
            // An unreadable link cannot establish ownership of a card.
            shared.save(nil)
        }
    }
}
