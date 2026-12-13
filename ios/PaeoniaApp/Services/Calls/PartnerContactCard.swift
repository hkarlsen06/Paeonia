import Contacts
import CryptoKit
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
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey, CNContactNamePrefixKey,
            CNContactNameSuffixKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactDepartmentNameKey,
            CNContactJobTitleKey, CNContactPhoneNumbersKey, CNContactImageDataKey, CNContactEmailAddressesKey,
            CNContactSocialProfilesKey, CNContactPostalAddressesKey, CNContactUrlAddressesKey,
            CNContactInstantMessageAddressesKey, CNContactBirthdayKey, CNContactDatesKey, CNContactRelationsKey,
            CNContactPreviousFamilyNameKey, CNContactPhoneticGivenNameKey, CNContactPhoneticMiddleNameKey,
            CNContactPhoneticFamilyNameKey, CNContactPhoneticOrganizationNameKey, CNContactNonGregorianBirthdayKey,
            CNContactTypeKey,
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

    nonisolated enum Lookup: @unchecked Sendable {
        case found(CNMutableContact)
        /// iOS says the card does not exist.
        case missing
        /// The app could not read it, so it may still exist.
        case unreadable
    }

    @concurrent
    static func lookUp(_ identifier: String) async -> Lookup {
        do {
            let contact = try CNContactStore().unifiedContact(withIdentifier: identifier, keysToFetch: keys)
            return (contact.mutableCopy() as? CNMutableContact).map(Lookup.found) ?? .unreadable
        } catch CNError.recordDoesNotExist {
            return .missing
        } catch {
            return .unreadable
        }
    }

    /// The card, or nil when it does not exist or the app may not read it.
    @concurrent
    static func card(_ identifier: String) async -> CNMutableContact? {
        if case let .found(contact) = await lookUp(identifier) { contact } else { nil }
    }

    @concurrent
    static func emailAddresses(on identifier: String) async -> [String] {
        guard accessIsGranted,
              let contact = try? CNContactStore().unifiedContact(
                withIdentifier: identifier, keysToFetch: [CNContactEmailAddressesKey as CNKeyDescriptor])
        else { return [] }
        return contact.emailAddresses.map { $0.value as String }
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

    nonisolated enum AddressSearch: Sendable {
        case found(String)
        case none
        /// Contacts could not be searched, so a card with the address may exist.
        case failed
    }

    /// The card that has Paeonia's address, such as the one left after the person merged
    /// Paeonia's card with their own.
    @concurrent
    static func card(withAddressOf userID: UUID) async -> AddressSearch {
        let predicate = CNContact.predicateForContacts(matchingEmailAddress: PartnerContact.address(for: userID))
        let keys = [CNContactIdentifierKey as CNKeyDescriptor]
        guard let contacts = try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys) else {
            return .failed
        }
        return contacts.first.map { .found($0.identifier) } ?? .none
    }

    /// Whether a card Paeonia made holds anything Paeonia did not write: another name or photo,
    /// any other field `CNContact` lets an app read (all but the note, which needs an entitlement),
    /// or rows other than Paeonia's two, such as after the person edited it or
    /// merged it with their own card, which can keep Paeonia's identifier. Paeonia then keeps to
    /// its rows and never deletes or rewrites the card, so what the person added stays.
    static func isTakenOver(_ contact: CNContact, from record: PartnerContact.Record) -> Bool {
        let userID = record.partnerUserID
        let names = [
            contact.familyName, contact.middleName, contact.namePrefix, contact.nameSuffix, contact.nickname,
            contact.organizationName, contact.departmentName, contact.jobTitle, contact.previousFamilyName,
            contact.phoneticGivenName, contact.phoneticMiddleName, contact.phoneticFamilyName,
            contact.phoneticOrganizationName,
        ]
        let onlyPaeoniasRows = contact.emailAddresses.allSatisfy { isAddress($0, of: userID) }
            && contact.socialProfiles.allSatisfy { isProfile($0, of: userID) }
        let noOtherFields = names.allSatisfy(\.isEmpty) && contact.phoneNumbers.isEmpty
            && contact.postalAddresses.isEmpty && contact.urlAddresses.isEmpty
            && contact.instantMessageAddresses.isEmpty && contact.birthday == nil && contact.dates.isEmpty
            && contact.contactRelations.isEmpty && contact.nonGregorianBirthday == nil && contact.contactType == .person
        return contact.givenName != record.name || photoDigest(contact.imageData) != record.photoDigest
            || !onlyPaeoniasRows || !noOtherFields
    }

    /// A short fingerprint of a photo, so the app can tell the one it wrote from one the person set.
    static func photoDigest(_ data: Data?) -> String? {
        data.map { SHA256.hash(data: $0).prefix(16).map { String(format: "%02x", $0) }.joined() }
    }

    static func hasRows(for userID: UUID, on contact: CNContact) -> Bool {
        contact.emailAddresses.contains { isAddress($0, of: userID) }
    }
}

// MARK: Changing and removing

nonisolated extension PartnerContactCard {
    nonisolated enum PhotoChange: Sendable {
        case keep
        case set(Data)
        /// The partner has no photo now.
        case remove
    }

    nonisolated enum UpdateResult: Sendable {
        case updated
        /// The person made the card theirs since the app last looked, so nothing was written.
        case takenOver
        case failed
    }

    /// Writes the name and the photo of a card Paeonia made, after checking the card as it is now.
    @concurrent
    static func update(
        _ record: PartnerContact.Record, name: String, photo: PhotoChange
    ) async -> UpdateResult {
        guard let contact = await card(record.contactID) else { return .failed }
        guard !isTakenOver(contact, from: record) else { return .takenOver }
        contact.givenName = name
        switch photo {
        case .keep: break
        case .set(let data): contact.imageData = data
        case .remove: contact.imageData = nil
        }
        let request = CNSaveRequest()
        request.update(contact)
        return execute(request, doing: "updating the partner's contact") ? .updated : .failed
    }

    /// Deletes a card Paeonia made that still shows only what Paeonia wrote, and takes Paeonia's
    /// rows off any other card, so a card the person has made theirs is never deleted. A card
    /// whose identifier is gone is looked for by its address, which a merge keeps. Whether the
    /// rows are gone. A card the app cannot read counts as still there.
    @concurrent
    @discardableResult
    static func remove(_ record: PartnerContact.Record) async -> Bool {
        guard accessIsGranted else { return false }
        let contact: CNMutableContact
        switch await locate(record) {
        case .found(let found): contact = found
        case .missing: return true
        case .unreadable: return false
        }
        let request = CNSaveRequest()
        let deletes = record.ownsCard && contact.identifier == record.contactID && !isTakenOver(contact, from: record)
        if deletes {
            request.delete(contact)
        } else {
            contact.emailAddresses.removeAll { isAddress($0, of: record.partnerUserID) }
            contact.socialProfiles.removeAll { isProfile($0, of: record.partnerUserID) }
            request.update(contact)
        }
        return execute(request, doing: deletes ? "deleting the partner's contact" : "taking Paeonia off a contact")
    }

    /// The card the record names, or the one with its address after a merge gave it a new identifier.
    @concurrent
    private static func locate(_ record: PartnerContact.Record) async -> Lookup {
        let byIdentifier = await lookUp(record.contactID)
        guard case .missing = byIdentifier else { return byIdentifier }
        switch await card(withAddressOf: record.partnerUserID) {
        case .failed: return .unreadable
        case .found(let merged): return await lookUp(merged)
        case .none:
            // The person may have taken the address off a merged card and left the profile.
            switch await card(withProfileOf: record.partnerUserID) {
            case .failed: return .unreadable
            case .found(let merged): return await lookUp(merged)
            case .none: return .missing
            }
        }
    }

    /// The card that has Paeonia's social profile. Contacts can search by email address but not by
    /// profile, so this reads every card the app may see, which only a rare cleanup needs.
    @concurrent
    private static func card(withProfileOf userID: UUID) async -> AddressSearch {
        let request = CNContactFetchRequest(keysToFetch: [CNContactSocialProfilesKey as CNKeyDescriptor])
        var match: String?
        do {
            try CNContactStore().enumerateContacts(with: request) { contact, stop in
                guard contact.socialProfiles.contains(where: { isProfile($0, of: userID) }) else { return }
                match = contact.identifier
                stop.pointee = true
            }
        } catch {
            return .failed
        }
        return match.map(AddressSearch.found) ?? .none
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
