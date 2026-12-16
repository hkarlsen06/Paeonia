import Foundation

/// The access feed and the signed invitation can arrive in either order.
/// Only a phone that was showing an invitation can carry its heart across the check.
enum RootPairingHandoff: Equatable {
    enum Wait { case access, partner }

    case idle
    case invitation(UUID)
    case connecting(UUID, Wait)
    case waiting(UUID, Wait)

    private var session: UUID? {
        switch self {
        case .idle: nil
        case .invitation(let id), .connecting(let id, _), .waiting(let id, _): id
        }
    }

    var showsHeart: Bool {
        switch self {
        case .connecting, .waiting(_, .access): true
        default: false
        }
    }

    var showsOptions: Bool {
        if case .waiting = self { return true }
        return false
    }

    /// A successful join can precede both live updates. Keep the same heart
    /// until the account route and the approved device agree on the couple.
    mutating func acceptedInvite() {
        if case let .invitation(session) = self { self = .connecting(session, .access) }
    }

    /// A partner can leave before this phone gets the shared key. Only an
    /// explicit recheck of both the directory and the route can end that wait.
    mutating func finishIfUnpaired(
        after previousCheck: Date?, access: EncryptionAccess, route: RootRoute
    ) -> Bool {
        guard self == .waiting(access.generation, .access),
              let checked = access.lastChecked, checked != previousCheck, !access.needsConnection,
              case let .access(owner, resolution) = route, let user = UUID(uuidString: owner.id),
              resolution.route == .unpaired || resolution.route == .invitePending ||
                resolution.route == .limitedAuthenticated,
              access.activeIdentity?.coupleID == nil,
              access.canOpen(user: user, couple: resolution.activeCoupleID) else { return false }
        self = .invitation(access.generation)
        return true
    }

    func updated(
        user: UUID?, access: EncryptionAccess, atInvitation: Bool, expectedCouple: UUID?
    ) -> Self {
        guard let user, let device = access.activeIdentity, device.userID == user,
              access.userID == user, access.offlineMembership == nil,
              access.state.cloudRecoveryOffer == nil, !access.offersImport else { return .idle }
        let session = access.generation
        if atInvitation, device.coupleID == nil, access.canOpen(user: user, couple: nil),
           self != .connecting(session, .access), self != .waiting(session, .access) {
            return .invitation(session)
        }
        guard atInvitation || expectedCouple != nil, self.session == session,
              let wait = reason(access, user: user, expectedCouple: expectedCouple) else { return .idle }
        if self == .waiting(session, wait) || access.needsConnection || access.issue != nil ||
            !access.state.requests.isEmpty {
            return .waiting(session, wait)
        }
        return .connecting(session, wait)
    }

    private func reason(_ access: EncryptionAccess, user: UUID, expectedCouple: UUID?) -> Wait? {
        switch access.state.phase {
        case .awaitingConfirmation:
            return access.state.automaticCheck == .invitation ? .partner : nil
        case .ready:
            guard access.canOpen(user: user, couple: nil) else { return nil }
            guard let expectedCouple else { return .access }
            return access.canOpen(user: user, couple: expectedCouple) ? nil : .access
        default:
            return nil
        }
    }
}
