import Contacts
import Foundation
import OSLog
import UIKit

/// The partner's card in Contacts, which the person adds from More or after a call
/// (`docs/calling-plan.md`, "Partner in Contacts"). The card holds the partner's name, their
/// Paeonia photo and one email address, `address(for:)`, which no mail server answers for. While
/// the card exists, calls name the partner by that address (`CallPartner.handle`), so iOS finds the
/// card and shows its photo and name on the Lock Screen and in Recents. A tap in Recents or on the
/// card's call buttons hands the address back, and the app calls the partner.
///
/// iOS finds a card for an email handle by its email address only, and Recents finds one for no
/// other handle, so the address is an email address, and the call system lists email handles,
/// because the card's call buttons send it as one. A social profile that names the app adds the
/// card's message button (`messageProfile(for:)`).
///
/// The card follows the partner: `sync` writes a new nickname or photo and forgets a card the
/// person deleted. Turning it off, leaving, signing out and deleting the account delete it.
@MainActor
@Observable
final class PartnerContact {
    static let shared = PartnerContact()

    /// The partner the card is for, as the app last wrote it.
    nonisolated struct Record: Codable, Equatable, Sendable {
        let partnerUserID: UUID
        let contactID: String
        let name: String
        /// Which photo the card has, so a new one is written once.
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
        case failed
    }

    private nonisolated enum Key {
        static let record = "paeonia.partnerContact.record"
        static let offerAnswered = "paeonia.partnerContact.offerAnswered"
    }

    /// The label of the card's address and the service of its social profile.
    private nonisolated static let service = "Paeonia"
    /// The Apple developer team that signs Paeonia, which the social profile names next to the app.
    private nonisolated static let teamID = "48ZSLD4RMP"
    /// The photo key of a card made before the partner's photo was on this phone, which no
    /// partner's key matches, so the next sync writes the photo.
    private nonisolated static let pendingPhoto = "pending"
    private nonisolated static let log = Logger(subsystem: "no.paeonia.app", category: "PartnerContact")
    /// Long enough for the ended screen and the system call UI to leave, as for the Siri question.
    private static let offerDelay: Duration = .seconds(2.5)

    private(set) var record: Record? = PartnerContact.storedRecord()
    /// Counts privacy purges, so a card made while one ran is deleted again.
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

    /// Asks iOS for Contacts the first time, and makes the card. Limited access is enough,
    /// because an app reads and changes the contacts it made.
    func link(_ partner: Partner) async -> LinkResult {
        let generation = forgetGeneration
        guard await Self.hasAccess() else { return .noAccess }
        if let record {
            guard await Self.deleteContact(record.contactID) else { return .failed }
            save(nil)
        }
        let photo = await Self.photo(for: partner)
        guard let contactID = await Self.makeContact(for: partner, photo: photo) else { return .failed }
        guard generation == forgetGeneration else {
            // The privacy purge ran while the card was being made, so it must not stay.
            await Self.deleteContact(contactID)
            return .failed
        }
        save(Record(
            partnerUserID: partner.userID, contactID: contactID, name: partner.name,
            photoKey: photo == nil && partner.photoAssetID != nil ? Self.pendingPhoto : partner.photoKey))
        Self.log.notice("added the partner to Contacts")
        return .linked
    }

    /// Brings the card in line with the partner. Forgets a card the person deleted, and deletes
    /// one made for an earlier partner. While iOS lets the app see no contacts, the card may still
    /// exist, so the record stays and leaving can still delete the card once access is back.
    func sync(_ partner: Partner) async {
        guard let record, Self.accessIsGranted else { return }
        guard record.partnerUserID == partner.userID else {
            await unlink()
            return
        }
        guard let contact = await Self.contact(record.contactID) else {
            Self.log.notice("the partner's contact is gone, so calls show the name again")
            save(nil)
            return
        }
        guard record.name != partner.name || record.photoKey != partner.photoKey else { return }
        let change = await Self.photoChange(from: record, to: partner)
        guard await Self.update(contact, name: partner.name, photo: change) else { return }
        // A photo that is not on this phone yet keeps the old key, so the next sync tries again.
        let photoKey = if case .keep = change { record.photoKey } else { partner.photoKey }
        save(Record(partnerUserID: partner.userID, contactID: record.contactID, name: partner.name, photoKey: photoKey))
        Self.log.notice("updated the partner's contact")
    }

    /// What the card's photo needs. A photo that is not on this phone yet stays as it is.
    private static func photoChange(from record: Record, to partner: Partner) async -> PhotoChange {
        guard record.photoKey != partner.photoKey else { return .keep }
        guard partner.photoAssetID != nil else { return .remove }
        return await photo(for: partner).map(PhotoChange.set) ?? .keep
    }

    /// Deletes the card. A card iOS would not delete keeps its record, so it can be tried again.
    @discardableResult
    func unlink() async -> Bool {
        guard let record else { return true }
        guard await Self.deleteContact(record.contactID) else { return false }
        save(nil)
        return true
    }

    /// For the privacy purge, which runs off the main actor: deletes the card and the record, and
    /// stops a card that is being made from staying (`link`).
    nonisolated static func forget() async {
        await MainActor.run {
            shared.forgetGeneration += 1
            shared.offerIsDue = false
        }
        UserDefaults.standard.removeObject(forKey: Key.offerAnswered)
        guard let record = storedRecord(), await deleteContact(record.contactID) else { return }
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

    // MARK: Contacts

    private nonisolated static var accessIsGranted: Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        return status == .authorized || status == .limited
    }

    @concurrent
    private nonisolated static func hasAccess() async -> Bool {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        return accessIsGranted
    }

    @concurrent
    private nonisolated static func makeContact(for partner: Partner, photo: Data?) async -> String? {
        let contact = CNMutableContact()
        contact.givenName = partner.name
        contact.imageData = photo
        contact.emailAddresses = [CNLabeledValue(label: service, value: address(for: partner.userID) as NSString)]
        if let profile = messageProfile(for: partner.userID) {
            contact.socialProfiles = [CNLabeledValue(label: service, value: profile)]
        }
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        do {
            try CNContactStore().execute(request)
            return contact.identifier
        } catch {
            log.error("adding the partner to Contacts failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A social profile that names Paeonia's bundle identifier. Without it the card's message button
    /// offers only Messages, and with it the button offers Paeonia, which opens Just us. It shows the
    /// address a second time on the card, which the developer accepted for the message button
    /// (2026-11-22). `CNSocialProfile` has no public way to name an app, but a vCard carries it as
    /// `x-bundleidentifiers`, and `CNContactVCardSerialization` reads it.
    private nonisolated static func messageProfile(for userID: UUID) -> CNSocialProfile? {
        let bundleID = Bundle.main.bundleIdentifier ?? "no.paeonia.app"
        let line = "X-SOCIALPROFILE;type=\(service);x-userid=\(userID.uuidString.lowercased());"
            + "x-teamidentifier=\(teamID);x-bundleidentifiers=\(bundleID):x-apple:"
            + address(for: userID).replacingOccurrences(of: "@", with: "%40")
        let card = "BEGIN:VCARD\r\nVERSION:3.0\r\nN:;Partner;;;\r\nFN:Partner\r\n\(line)\r\nEND:VCARD\r\n"
        let contacts = try? CNContactVCardSerialization.contacts(with: Data(card.utf8))
        guard let profile = contacts?.first?.socialProfiles.first?.value else {
            log.error("the message profile did not parse, so the card has no message button for Paeonia")
            return nil
        }
        return profile
    }

    @concurrent
    private nonisolated static func contact(_ identifier: String) async -> CNMutableContact? {
        let keys = [CNContactGivenNameKey, CNContactImageDataKey] as [CNKeyDescriptor]
        let contact = try? CNContactStore().unifiedContact(withIdentifier: identifier, keysToFetch: keys)
        return contact?.mutableCopy() as? CNMutableContact
    }

    nonisolated enum PhotoChange: Sendable {
        case keep
        case set(Data)
        /// The partner has no photo now.
        case remove
    }

    /// Changes only the name and the photo, so anything the person added to the card stays.
    @concurrent
    private nonisolated static func update(
        _ contact: CNMutableContact, name: String, photo: PhotoChange
    ) async -> Bool {
        contact.givenName = name
        switch photo {
        case .keep: break
        case .set(let data): contact.imageData = data
        case .remove: contact.imageData = nil
        }
        let request = CNSaveRequest()
        request.update(contact)
        do {
            try CNContactStore().execute(request)
            return true
        } catch {
            log.error("updating the partner's contact failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Whether the card is gone, because it was deleted or no longer exists. Without access the app
    /// cannot tell, so it counts as still there.
    @concurrent
    @discardableResult
    private nonisolated static func deleteContact(_ identifier: String) async -> Bool {
        guard accessIsGranted else { return false }
        guard let contact = await contact(identifier) else { return true }
        let request = CNSaveRequest()
        request.delete(contact)
        do {
            try CNContactStore().execute(request)
            return true
        } catch {
            log.error("deleting the partner's contact failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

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
