import Foundation
import OSLog
import UIKit

/// The partner in Contacts, which the person adds from More or after a call (`docs/calling-plan.md`,
/// "Partner in Contacts"). Paeonia either makes a card with the partner's name and Paeonia photo,
/// or adds its rows to the card the person already has for them, which keeps that card's own name
/// and photo (`PartnerContactCard`). While the card exists, calls name the partner by the address
/// on it, `address(for:)`, which no mail server answers for (`CallPartner.handle`), so iOS finds
/// the card and shows its photo and name on the Lock Screen and in Recents. A tap in Recents or on
/// the card's buttons hands the address back, and the app calls the partner or opens Just us.
///
/// iOS finds a card for an email handle by its email address only, and Recents finds one for no
/// other handle, so the address is an email address, and the call system lists email handles,
/// because the card's call buttons send it as one.
///
/// `sync` writes a new nickname or photo to a card Paeonia made, and forgets a card the person
/// deleted or took the address off. Turning it off, leaving, signing out and deleting the account
/// delete a card Paeonia made and take Paeonia's rows off the person's own.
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
        let name: String
        /// Which photo a card Paeonia made has, so a new one is written once.
        let photoKey: String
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

    private nonisolated enum Key {
        static let record = "paeonia.partnerContact.record"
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

    /// The partner's address on the card and in calls. Only this phone compares it, against the
    /// partner it knows, so the first part of their id is enough and keeps the card short.
    nonisolated static func address(for userID: UUID) -> String {
        "\(userID.uuidString.prefix(8).lowercased())@call.paeonia.no"
    }

    /// The partner whose card exists, for a call reported on any thread, a locked phone included.
    nonisolated static func linkedPartnerID() -> UUID? {
        storedRecord()?.partnerUserID
    }

    private nonisolated static func storedRecord() -> Record? {
        guard let data = UserDefaults.standard.data(forKey: Key.record) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func save(_ record: Record?) {
        self.record = record
        if let record, let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: Key.record)
        } else {
            UserDefaults.standard.removeObject(forKey: Key.record)
        }
    }

    // MARK: Adding, following and removing the card

    /// Makes a card for the partner, after asking iOS for Contacts the first time.
    func link(_ partner: Partner) async -> LinkResult {
        let generation = forgetGeneration
        guard await PartnerContactCard.requestAccess() else { return .noAccess }
        guard await unlink() else { return .failed }
        let photo = await Self.photo(for: partner)
        guard let contactID = await PartnerContactCard.make(name: partner.name, photo: photo, for: partner.userID)
        else { return .failed }
        let photoKey = photo == nil && partner.photoAssetID != nil ? Self.pendingPhoto : partner.photoKey
        return await keep(
            Record(
                partnerUserID: partner.userID, contactID: contactID, ownsCard: true, name: partner.name,
                photoKey: photoKey),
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
                partnerUserID: partner.userID, contactID: contactID, ownsCard: false, name: partner.name,
                photoKey: partner.photoKey),
            madeIn: generation)
    }

    /// Saves the record, unless the privacy purge ran while the card was being made, in which
    /// case the card must not stay.
    private func keep(_ record: Record, madeIn generation: Int) async -> LinkResult {
        guard generation == forgetGeneration else {
            await PartnerContactCard.remove(record.contactID, ownsCard: record.ownsCard, for: record.partnerUserID)
            return .failed
        }
        save(record)
        PartnerContactCard.log.notice("added the partner to Contacts, own card=\(!record.ownsCard)")
        return .linked
    }

    /// Brings the card in line with the partner. Forgets a card the person deleted or took the
    /// address off, and removes one made for an earlier partner. While iOS lets the app see no
    /// contacts, the card may still exist, so the record stays and leaving can still remove the
    /// card once access is back.
    func sync(_ partner: Partner) async {
        guard let record, PartnerContactCard.accessIsGranted else { return }
        guard record.partnerUserID == partner.userID else {
            await unlink()
            return
        }
        guard let contact = await PartnerContactCard.card(record.contactID),
              PartnerContactCard.hasRows(for: partner.userID, on: contact)
        else {
            await follow(record, of: partner)
            return
        }
        guard record.ownsCard else { return }
        guard !PartnerContactCard.isTakenOver(contact, from: record.name) else {
            PartnerContactCard.log.notice("the person made the partner's contact theirs, so Paeonia keeps to its rows")
            save(Record(
                partnerUserID: record.partnerUserID, contactID: record.contactID, ownsCard: false, name: record.name,
                photoKey: record.photoKey))
            return
        }
        guard record.name != partner.name || record.photoKey != partner.photoKey else { return }
        let change = await Self.photoChange(from: record, to: partner)
        guard await PartnerContactCard.update(contact, name: partner.name, photo: change) else { return }
        // A photo that is not on this phone yet keeps the old key, so the next sync tries again.
        let photoKey = if case .keep = change { record.photoKey } else { partner.photoKey }
        save(Record(
            partnerUserID: partner.userID, contactID: record.contactID, ownsCard: true, name: partner.name,
            photoKey: photoKey))
        PartnerContactCard.log.notice("updated the partner's contact")
    }

    /// Follows the address to the card that has it now, which a merge in Contacts leaves. The person
    /// merged it into their own, so Paeonia keeps to its rows there. Without such a card, the person
    /// deleted it, and calls show the name again.
    private func follow(_ record: Record, of partner: Partner) async {
        guard let merged = await PartnerContactCard.cardID(withAddressOf: partner.userID) else {
            PartnerContactCard.log.notice("the partner's contact is gone, so calls show the name again")
            save(nil)
            return
        }
        PartnerContactCard.log.notice("the partner's contact was merged into another, which Paeonia follows")
        save(Record(
            partnerUserID: partner.userID, contactID: merged, ownsCard: false, name: partner.name,
            photoKey: partner.photoKey))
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
        guard await PartnerContactCard.remove(record.contactID, ownsCard: record.ownsCard, for: record.partnerUserID)
        else { return false }
        save(nil)
        return true
    }

    /// For the privacy purge, which runs off the main actor: removes the card and the record, and
    /// stops a card that is being made from staying (`keep`).
    nonisolated static func forget() async {
        await MainActor.run {
            shared.forgetGeneration += 1
            shared.offerIsDue = false
        }
        UserDefaults.standard.removeObject(forKey: Key.offerAnswered)
        guard let record = storedRecord(),
              await PartnerContactCard.remove(record.contactID, ownsCard: record.ownsCard, for: record.partnerUserID)
        else { return }
        UserDefaults.standard.removeObject(forKey: Key.record)
        await MainActor.run { shared.record = nil }
    }

    // MARK: The question after a call

    /// Offers the card once, after a call that went, when the person has not added it or said no.
    /// Whether it will offer after this call, so Siri's question waits for a later call.
    @discardableResult
    func offerAfterCall() -> Bool {
        guard !isLinked, !UserDefaults.standard.bool(forKey: Key.offerAnswered) else { return false }
        Task {
            try? await Task.sleep(for: Self.offerDelay)
            guard UIApplication.shared.applicationState == .active, !isLinked else { return }
            offerIsDue = true
        }
        return true
    }

    /// Either answer is final for the question after a call. More still has the switch.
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
        if let data = await ProfilePhotoImageProviderFactory.shared?.profilePhotoData(for: partner.photoAssetID),
           let image = await MemoryImageDecoding.downsample(data, maxPixelSize: 1_024) {
            return image.jpegData(compressionQuality: 0.9)
        }
        return PaeoniaAppGroup.partnerAvatarData()
    }
}
