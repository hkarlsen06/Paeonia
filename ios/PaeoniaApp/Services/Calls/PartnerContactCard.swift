import Contacts
import Foundation
import OSLog

/// The Contacts work behind `PartnerContact`: a card Paeonia makes for the partner, or Paeonia's two
/// rows on a card the person already has. The rows are the partner's address as an email address,
/// which calls and Recents find the card by, and a social profile that names the app, which adds
/// Paeonia to the card's message button.
nonisolated enum PartnerContactCard {
    /// The label of the address and the service of the social profile.
    static let service = "Paeonia"
    /// The Apple developer team that signs Paeonia, which the social profile names next to the app.
    private static let teamID = "48ZSLD4RMP"
    static let log = Logger(subsystem: "no.paeonia.app", category: "PartnerContact")

    private static var keys: [CNKeyDescriptor] {
        [
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey, CNContactImageDataKey,
            CNContactEmailAddressesKey, CNContactSocialProfilesKey,
        ] as [CNKeyDescriptor]
    }

    static var accessIsGranted: Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        return status == .authorized || status == .limited
    }

    /// Whether iOS lets the app see every contact, so a card can be picked from all of them.
    static var hasFullAccess: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    /// Asks iOS the first time. Limited access is enough, because an app reads and changes the
    /// contacts it made and the ones the person shared with it.
    @concurrent
    static func requestAccess() async -> Bool {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        return accessIsGranted
    }

    // MARK: Making and finding cards

    /// Makes a card with the partner's name, photo and Paeonia's rows, and returns its identifier.
    @concurrent
    static func make(name: String, photo: Data?, for userID: UUID) async -> String? {
        let contact = CNMutableContact()
        contact.givenName = name
        contact.imageData = photo
        addRows(for: userID, to: contact)
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        return execute(request, doing: "adding the partner to Contacts") ? contact.identifier : nil
    }

    nonisolated enum AddResult: Sendable {
        case added
        /// iOS lets no app change this card, even with full access. The developer's emergency
        /// contact was such a card on 2026-11-22, while another contact took the rows.
        case protected
        case failed
    }

    /// Adds Paeonia's rows to a card the person has, and leaves everything else on it as it was.
    @concurrent
    static func addRows(for userID: UUID, toCard identifier: String) async -> AddResult {
        guard let contact = await card(identifier) else { return .failed }
        addRows(for: userID, to: contact)
        let request = CNSaveRequest()
        request.update(contact)
        do {
            try CNContactStore().execute(request)
            return .added
        } catch CNError.recordNotWritable {
            log.notice("iOS lets no app change the partner's contact")
            return .protected
        } catch {
            log.error("adding Paeonia to the partner's contact failed: \(error.localizedDescription, privacy: .public)")
            return .failed
        }
    }

    /// The card, or nil when it no longer exists or the app may not see it.
    @concurrent
    static func card(_ identifier: String) async -> CNMutableContact? {
        let contact = try? CNContactStore().unifiedContact(withIdentifier: identifier, keysToFetch: keys)
        return contact?.mutableCopy() as? CNMutableContact
    }

    /// A contact the app may see, as the finder lists it.
    nonisolated struct Match: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
    }

    /// The contacts the app may see whose name matches, the way Contacts' own search matches.
    @concurrent
    static func visibleCards(named query: String) async -> [Match] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, accessIsGranted else { return [] }
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
        let contacts = (try? CNContactStore().unifiedContacts(
            matching: CNContact.predicateForContacts(matchingName: query), keysToFetch: keys)) ?? []
        return contacts.compactMap { contact in
            CNContactFormatter.string(from: contact, style: .fullName).map { Match(id: contact.identifier, name: $0) }
        }
    }

    /// The card that has Paeonia's address, such as the one left after the person merged
    /// Paeonia's card with their own.
    @concurrent
    static func cardID(withAddressOf userID: UUID) async -> String? {
        let predicate = CNContact.predicateForContacts(matchingEmailAddress: PartnerContact.address(for: userID))
        let keys = [CNContactIdentifierKey as CNKeyDescriptor]
        return (try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys))?.first?.identifier
    }

    /// Whether a card Paeonia made no longer looks like it: the person renamed it, gave it a last
    /// name or a phone number, or merged it with their own card, which can keep Paeonia's
    /// identifier. Paeonia then keeps to its rows, so the name and photo the person chose stay.
    static func isTakenOver(_ contact: CNContact, from name: String) -> Bool {
        contact.givenName != name || !contact.familyName.isEmpty || !contact.phoneNumbers.isEmpty
    }

    static func hasRows(for userID: UUID, on contact: CNContact) -> Bool {
        contact.emailAddresses.contains { isAddress($0, of: userID) }
    }

    // MARK: Changing and removing

    nonisolated enum PhotoChange: Sendable {
        case keep
        case set(Data)
        /// The partner has no photo now.
        case remove
    }

    /// Changes only the name and the photo of a card Paeonia made, so anything the person added stays.
    @concurrent
    static func update(_ contact: CNMutableContact, name: String, photo: PhotoChange) async -> Bool {
        contact.givenName = name
        switch photo {
        case .keep: break
        case .set(let data): contact.imageData = data
        case .remove: contact.imageData = nil
        }
        let request = CNSaveRequest()
        request.update(contact)
        return execute(request, doing: "updating the partner's contact")
    }

    /// Deletes a card Paeonia made, or takes Paeonia's rows off the person's own card. Whether
    /// they are gone. Without access the app cannot tell, so they count as still there.
    @concurrent
    @discardableResult
    static func remove(_ identifier: String, ownsCard: Bool, for userID: UUID) async -> Bool {
        guard accessIsGranted else { return false }
        guard let contact = await card(identifier) else { return true }
        let request = CNSaveRequest()
        if ownsCard {
            request.delete(contact)
        } else {
            contact.emailAddresses.removeAll { isAddress($0, of: userID) }
            contact.socialProfiles.removeAll { isProfile($0, of: userID) }
            request.update(contact)
        }
        return execute(request, doing: ownsCard ? "deleting the partner's contact" : "taking Paeonia off a contact")
    }

    // MARK: Paeonia's rows

    private static func addRows(for userID: UUID, to contact: CNMutableContact) {
        let address = PartnerContact.address(for: userID)
        if !contact.emailAddresses.contains(where: { isAddress($0, of: userID) }) {
            contact.emailAddresses.append(CNLabeledValue(label: service, value: address as NSString))
        }
        if !contact.socialProfiles.contains(where: { isProfile($0, of: userID) }),
           let profile = messageProfile(for: userID) {
            contact.socialProfiles.append(CNLabeledValue(label: service, value: profile))
        }
    }

    private static func isAddress(_ entry: CNLabeledValue<NSString>, of userID: UUID) -> Bool {
        (entry.value as String).caseInsensitiveCompare(PartnerContact.address(for: userID)) == .orderedSame
    }

    private static func isProfile(_ entry: CNLabeledValue<CNSocialProfile>, of userID: UUID) -> Bool {
        entry.value.service == service && entry.value.username == PartnerContact.address(for: userID)
    }

    /// A social profile that names Paeonia's bundle identifier. Without it the card's message button
    /// offers only Messages, and with it the button offers Paeonia, which opens Just us. It shows the
    /// address a second time on the card, which the developer accepted for the message button
    /// (2026-11-22). `CNSocialProfile` has no public way to name an app, but a vCard carries it as
    /// `x-bundleidentifiers`, and `CNContactVCardSerialization` reads it.
    private static func messageProfile(for userID: UUID) -> CNSocialProfile? {
        let bundleID = Bundle.main.bundleIdentifier ?? "no.paeonia.app"
        let line = "X-SOCIALPROFILE;type=\(service);x-userid=\(userID.uuidString.lowercased());"
            + "x-teamidentifier=\(teamID);x-bundleidentifiers=\(bundleID):x-apple:"
            + PartnerContact.address(for: userID).replacingOccurrences(of: "@", with: "%40")
        let card = "BEGIN:VCARD\r\nVERSION:3.0\r\nN:;Partner;;;\r\nFN:Partner\r\n\(line)\r\nEND:VCARD\r\n"
        let contacts = try? CNContactVCardSerialization.contacts(with: Data(card.utf8))
        guard let profile = contacts?.first?.socialProfiles.first?.value else {
            log.error("the message profile did not parse, so the card has no message button for Paeonia")
            return nil
        }
        return profile
    }

    private static func execute(_ request: CNSaveRequest, doing work: String) -> Bool {
        do {
            try CNContactStore().execute(request)
            return true
        } catch {
            log.error("\(work, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
