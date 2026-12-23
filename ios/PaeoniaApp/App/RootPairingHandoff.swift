import Foundation

/// The access feed and the device directory can arrive in either order.
/// Only a committed pairing can celebrate. It gives no access to the couple's content.
enum RootPairingHandoff: Hashable {
    enum Wait: Hashable { case access, partner }

    case idle
    case invitation(UUID)
    case connecting(UUID, Wait)
    case waiting(UUID, Wait)
    case celebrating(UUID, couple: UUID)

    private var session: UUID? {
        switch self {
        case .idle: nil
        case .invitation(let id), .connecting(let id, _), .waiting(let id, _), .celebrating(let id, _): id
        }
    }

    var showsHeart: Bool {
        switch self {
        case .connecting, .waiting(_, .access): true
        default: false
        }
    }

    /// What the root shows for this step.
    enum Screen: Hashable { case root, heart, celebration }

    var screen: Screen {
        if showsHeart { return .heart }
        return showsCelebration ? .celebration : .root
    }

    /// The step before showed the same signed-in person's open invitation or their pairing, so
    /// what leaves the screen may fade. The keys are often no longer ready by then, because
    /// the phone hears about the partner's keys before the reply to its own join.
    func continues(_ previous: Self) -> Bool {
        session != nil && session == previous.session
    }

    /// Two unlocked phones can agree on their keys in a tenth of a second. If the heart left while
    /// it still replaced the invitation, the invitation would come back whole for a moment, so the
    /// celebration waits until the heart has arrived.
    func thenCelebration(_ next: Self, heartIsArriving: Bool) -> Self {
        heartIsArriving && showsHeart && !next.showsHeart ? self : next
    }

    var showsOptions: Bool {
        if case .waiting = self { return true }
        return false
    }

    var showsCelebration: Bool {
        if case .celebrating = self { return true }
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
              access.canOpen(user: user, couple: resolution.keyedCoupleID) else { return false }
        self = .invitation(access.generation)
        return true
    }

    func updated(
        user: UUID?, access: EncryptionAccess, atInvitation: Bool, expectedCouple: UUID?, previewingPair: Bool = false
    ) -> Self {
        guard let user, let device = access.activeIdentity, device.userID == user,
              access.userID == user, access.offlineMembership == nil,
              access.state.cloudRecoveryOffer == nil else { return .idle }
        let session = access.generation
        // A saved launch preview has not committed a route. Do not flash the
        // check or announce a pairing while the launch answer is in flight.
        if previewingPair, access.state.firstPairingCheck != nil {
            return .connecting(session, .access)
        }
        // A signature arriving during the orbit must not replace the running timeline.
        if let expectedCouple, self == .celebrating(session, couple: expectedCouple),
           access.canOpen(user: user, couple: expectedCouple) { return self }
        if atInvitation, device.coupleID == nil, access.canOpen(user: user, couple: nil),
           self != .connecting(session, .access), self != .waiting(session, .access) {
            return .invitation(session)
        }
        let needsHelp = access.needsConnection || access.issue != nil || !access.state.requests.isEmpty
        if let expectedCouple, let presentation = beforeFirstCheck(
            access.state, session: session, couple: expectedCouple, needsHelp: needsHelp
        ) {
            return presentation
        }
        guard atInvitation || expectedCouple != nil, self.session == session, !showsCelebration,
              let wait = reason(access, user: user, expectedCouple: expectedCouple) else { return .idle }
        if self == .waiting(session, wait) || needsHelp {
            return .waiting(session, wait)
        }
        return .connecting(session, wait)
    }

    /// Give a private invitation its usual moment to finish with both profiles.
    /// A manual check or a longer wait comes after the profile-free celebration.
    func beforeFirstCheck(
        _ state: EncryptionAccessState, session: UUID, couple: UUID, needsHelp: Bool
    ) -> Self? {
        guard state.firstPairingCheck == couple else { return nil }
        if state.automaticCheck == .invitation, self.session == session, !showsCelebration,
           self != .waiting(session, .partner), !needsHelp {
            return .connecting(session, .partner)
        }
        return .celebrating(session, couple: couple)
    }

    private func reason(_ access: EncryptionAccess, user: UUID, expectedCouple: UUID?) -> Wait? {
        switch access.state.phase {
        case .verify, .awaitingConfirmation:
            return access.state.firstPairingCheck == nil ? nil : .access
        case .ready:
            guard access.canOpen(user: user, couple: nil) else { return nil }
            guard let expectedCouple else { return .access }
            return access.canOpen(user: user, couple: expectedCouple) ? nil : .access
        default:
            return nil
        }
    }
}

extension EncryptionAccessState {
    /// Recovery, key changes and later generations keep their own screens.
    var firstPairingCheck: UUID? {
        guard let scope = verificationScope, scope.isFirstConnection, change == nil else { return nil }
        switch phase {
        case .verify: return scope.couple
        case .awaitingConfirmation where automaticCheck == .invitation: return scope.couple
        default: return nil
        }
    }
}
