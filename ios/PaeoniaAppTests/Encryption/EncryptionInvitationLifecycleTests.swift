import Foundation
import Security
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionInvitationLifecycleTests {
    private typealias Invitation = EncryptionAutomaticInviteTests.Invitation

    @Test func signOutErasesEvenLockedInvitationsButKeepsReplayEvidenceUntilExpiry() async throws {
        let invitation = try await Invitation()
        let phone = invitation.phones.bob
        let storage = InvitationStorage(phone.storage)
        let store = EncryptionInvitationStore(storage)
        let vault = EncryptionVault(user: phone.user, storage: storage)
        let client = EncryptionCoordinator(vault: vault, remote: phone)
        _ = try await client.resolve()
        let pins = try vault.pins()
        let claim = try #require(try store.claim(invitation.token.id))
        let before = try storage.invitationNames()
        try store.retireAfterDeparture(keeping: nil)
        let closed = try #require(try storage.invitationNames().subtracting(before).first)
        let observed = try observe(try await phone.directory().activePair(), using: storage)
        let captured = try store.capture(invitation.token)
        let names = try storage.invitationNames()
        let bearers = names.filter(EncryptionInvitationStore.isBearer)
        let evidence = names.subtracting(bearers)
        try #require(evidence.contains(closed) && evidence.contains(observed.key))
        try #require(bearers.count >= 2)

        storage.block(bearers)
        try store.sweep(all: true)
        storage.block([])
        #expect(try storage.invitationNames() == evidence)
        #expect(throws: ContentProtectionError.missingKey) { try store.incoming(captured) }
        #expect(try store.claim(invitation.token.id)?.transcript == claim.transcript)
        try store.sweep()
        #expect(try storage.invitationNames() == evidence)
        try storage.expire(evidence)
        try store.sweep()
        #expect(try storage.invitationNames().isEmpty)
        #expect(try store.claim(invitation.token.id) == nil)
        #expect(try vault.pins() == pins)
    }

    @Test func aVerifiedRelationshipLeavesNoInvitationTheServiceNeverRouted() async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        _ = try await phones.bob.resolve()
        #expect(try await phones.alice.resolve().state.phase == .ready)
        let pair = try await phones.alice.directory().activePair()
        // Two more links she shared and nobody opened. The service names neither, so nothing local points at them.
        for _ in 0 ..< 2 {
            _ = try invitation.shared.share(
                id: UUID(), code: "0ABCDE", expiresAt: Date(timeIntervalSinceNow: 300),
                accountHash: pair.own.transcript.transcriptHash
            )
        }
        let storage = phones.alice.storage
        let before = Set(try storage.names(synchronized: false).filter(EncryptionInvitationStore.isCredential))
        let bearers = before.filter(EncryptionInvitationStore.isBearer)
        try #require(bearers.count >= 2)

        #expect(try await phones.alice.resolve().state.phase == .ready)

        // The receipts stay as replay evidence until they expire.
        let after = Set(try storage.names(synchronized: false).filter(EncryptionInvitationStore.isCredential))
        #expect(after == before.subtracting(bearers))
    }

    @Test func aFailedDeletionLeavesOnlyThatInvitationForTheSignOutRetry() async throws {
        let invitation = try await Invitation()
        let phone = invitation.phones.bob
        _ = try await phone.resolve()
        let storage = InvitationStorage(phone.storage)
        let store = EncryptionInvitationStore(storage)
        _ = try store.capture(invitation.token)
        let names = try storage.invitationNames()
        let bearers = names.filter(EncryptionInvitationStore.isBearer)
        let evidence = names.subtracting(bearers)
        try #require(bearers.count > 1 && !evidence.isEmpty)
        let first = try #require(bearers.min())
        storage.refuseRemoval(of: first)
        #expect(throws: ContentProtectionError.locked) { try store.sweep(all: true) }
        #expect(try storage.invitationNames() == evidence.union([first]))
        storage.refuseRemoval(of: nil)
        try store.sweep(all: true)
        #expect(try storage.invitationNames() == evidence)
    }

    @Test(arguments: [true, false])
    func anUnreadableObservationCannotBlockDepartureOrLeaveOtherInvitationsOpen(locked: Bool) async throws {
        let phones = try await RestorePair()
        _ = try await phones.confirm()
        let phone = phones.alice
        let pair = try await phone.directory().activePair()
        let storage = InvitationStorage(phone.storage)
        let vault = EncryptionVault(user: phone.user, storage: storage)
        let first = try observe(pair, using: storage)
        let second = try observe(pair, using: storage)
        let (broken, healthy) = first.key < second.key ? (first, second) : (second, first)
        if locked {
            storage.block([broken.key])
        } else {
            try storage.insert(Data([0]), name: broken.key, synchronized: false)
        }

        var separated = await phones.server.state
        separated.couple = nil
        await phones.server.rewind(separated)
        let client = EncryptionCoordinator(vault: vault, remote: phone)
        let personal = try await client.resolve()
        #expect(personal.session?.identity.coupleID == nil)
        let ended = EncryptionPin(owner: pair.own, pair: pair, ended: true)
        #expect(try EncryptionPin.highest(vault.pins(), for: pair.coupleID) == ended)
        #expect(try vault.item(ended.itemName, sync: true) != nil)
        #expect(try !storage.invitationNames().contains(healthy.bearer))

        // A delayed copy of the credential cannot undo the recorded closure.
        storage.block([])
        try storage.insert(healthy.value, name: healthy.bearer, synchronized: false)
        let store = EncryptionInvitationStore(storage)
        #expect(try store.credential(healthy.route, pair: pair) == nil)
        #expect(await phones.server.attempts.isEmpty)
    }

    nonisolated enum Failure: CaseIterable, Sendable { case bearer, lostObservation, reservation }

    @Test(arguments: Failure.allCases, [true, false])
    func aFailedInvitationRequiresCodeComparison(failure: Failure, inviter: Bool) async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        let phone = inviter ? phones.alice : phones.bob
        let other = inviter ? phones.bob : phones.alice
        let waiting = try await other.resolve()
        guard case .awaitingConfirmation(let theirs) = waiting.state.phase else { throw RestoreError.unexpected }
        #expect(waiting.state.waitingForInviteProposal == !inviter)
        if failure == .reservation {
            // Persist the observation so the failed insert is the claim before propose or accept.
            let store = EncryptionInvitationStore(phone.storage)
            let pair = try await phone.directory().activePair()
            try #require(try store.credential(invitation.route, pair: pair) != nil)
        }
        let storage = InvitationStorage(phone.storage, failure: failure)
        let client = EncryptionCoordinator(vault: .init(user: phone.user, storage: storage), remote: phone)
        let manual = try await client.resolve()
        guard case .verify(let mine) = manual.state.phase else { throw RestoreError.unexpected }
        #expect(manual.state.automaticCheck == nil && manual.state.needsOnlyTheirCode == inviter)
        #expect(manual.session?.identity.epochID == nil && manual.verifiedDirectory == nil)
        await #expect(throws: ContentProtectionError.unverified) { try await client.resolve(.verify(code: mine)) }
        #expect(await phones.server.attempts == (inviter ? [.propose] : []))

        _ = try await client.resolve(.verify(code: theirs))
        if !inviter {
            guard case .verify = try await other.resolve().state.phase else { throw RestoreError.unexpected }
            _ = try await other.resolve(.verify(code: mine))
        }
        let confirmed = try await client.resolve()
        let peer = try await other.ready()
        #expect(confirmed.state.phase == .ready && confirmed.state.checkedPair?.method == nil)
        #expect(confirmed.session?.identity.epochID == peer.identity.epochID)
        #expect(await phones.server.attempts == [.propose, .accept])
    }

    @Test(arguments: [true, false])
    func aLockedInvitationWaitsForUnlockBeforeAcceptingThePartnersProposal(reservation: Bool) async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        let phone = phones.alice
        let storage = InvitationStorage(phone.storage)
        let client = EncryptionCoordinator(vault: .init(user: phone.user, storage: storage), remote: phone)
        let initial = try await client.resolve()
        guard case .awaitingConfirmation = initial.state.phase else { throw RestoreError.unexpected }
        _ = try await phones.bob.resolve()
        let bearers = try storage.invitationNames().filter(EncryptionInvitationStore.isBearer)
        try #require(!bearers.isEmpty)
        if reservation {
            storage.lockInvitationWrites(true)
        } else {
            storage.block(bearers)
        }
        let blocked = try await client.resolve()
        #expect(blocked.state.phase == initial.state.phase)
        #expect(blocked.state.automaticCheck == .invitation)
        #expect(blocked.state.checkedPair == nil && blocked.verifiedDirectory == nil)
        #expect(blocked.session?.identity.epochID == nil)
        #expect(await phones.server.state.epochs.first?.acceptedBy == nil)
        #expect(await phones.server.attempts == [.propose])
        storage.block([])
        storage.lockInvitationWrites(false)
        let confirmed = try await client.resolve()
        #expect(confirmed.state.phase == .ready)
        #expect(confirmed.state.checkedPair?.method == .invitation)
        let other = try await phones.bob.ready()
        #expect(confirmed.session?.identity.epochID == other.identity.epochID)
        #expect(await phones.server.attempts == [.propose, .accept])
    }

    @Test func aSecondInviterNeedsTheCodeAndItsSyncedPinAvoidsAnotherApproval() async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        let first = phones.alice
        _ = try await first.resolve()
        let proposal = try await phones.bob.resolve()
        guard case .awaitingConfirmation(let code) = proposal.state.phase else { throw RestoreError.unexpected }
        let other = try await enrollAnotherInstallation(of: first)
        try #require(await other.directory().privateInvite?.id == invitation.route.id)
        let check = try await other.resolve()
        guard case .verify = check.state.phase else { throw RestoreError.unexpected }
        #expect(check.state.automaticCheck == nil && check.state.needsOnlyTheirCode)
        #expect(check.session?.identity.epochID == nil)
        #expect(await phones.server.state.epochs.first?.acceptedBy == nil)

        let confirmed = try await other.resolve(.verify(code: code))
        try #require(confirmed.state.phase == .ready)
        let session = try #require(confirmed.session)
        let accepted = try #require(await phones.server.state.epochs.first)
        #expect(accepted.acceptedBy == session.identity.deviceID)
        let beforeSync = try await first.resolve()
        guard case .verify = beforeSync.state.phase else { throw RestoreError.unexpected }
        #expect(beforeSync.session?.identity.epochID == nil)

        let pair = try await other.directory().activePair()
        let name = EncryptionPin(owner: pair.own, pair: pair).itemName
        let pin = try #require(try other.storage.read(name, synchronized: true))
        try first.storage.insert(pin, name: name, synchronized: true)
        let resumed = try await first.ready()
        #expect(resumed.identity.deviceID != session.identity.deviceID)
        #expect(resumed.identity.epochID == accepted.id)
        #expect(try await phones.bob.ready().epochs == resumed.epochs)
        #expect(await phones.server.state.epochs.first?.acceptance == accepted.acceptance)
        #expect(await phones.server.attempts.filter { $0 == .accept }.count == 1)
    }

    private func enrollAnotherInstallation(of first: RestorePhone) async throws -> RestorePhone {
        let account = try #require(try await first.directory().account.current())
        let vault = EncryptionVault(user: first.user, storage: first.storage)
        let secret = try #require(try vault.secret(for: account.archiveID, synchronized: true))
        let phone = RestorePhone(user: first.user, peer: first.peer, server: first.server)
        let enrolling = ApprovingPhone(phone: phone, board: ApprovalBoard(server: first.server))
        try enrolling.vault.save(secret, for: account.archiveID, synchronized: true)
        _ = try await enrolling.resolve()
        return phone
    }

    private struct Observation {
        let route: PrivateInvitationRoute
        let key: String
        let bearer: String
        let value: Data
    }

    private func observe(_ pair: VerifiedPair, using storage: InvitationStorage) throws -> Observation {
        let store = EncryptionInvitationStore(storage)
        let expiry = Date(timeIntervalSinceNow: 300)
        let token = try store.share(
            id: UUID(), code: "0ABCDE", expiresAt: expiry, accountHash: pair.own.transcript.transcriptHash
        )
        let route = PrivateInvitationRoute(id: token.id, inviterID: pair.own.userID, joinerID: pair.peer.userID,
                                           expiresAt: expiry.ISO8601Format(.init(includingFractionalSeconds: true)))
        let before = try storage.invitationNames()
        let bearer = try #require(before.first {
            EncryptionInvitationStore.isBearer($0) && $0.hasSuffix(token.id.encryptionID)
        })
        let value = try #require(try storage.read(bearer, synchronized: false))
        try #require(try store.credential(route, pair: pair) != nil)
        let key = try #require(try storage.invitationNames().subtracting(before).first)
        return Observation(route: route, key: key, bearer: bearer, value: value)
    }
}

extension EncryptionInvitationLifecycleTests {
    @Test func onlyTheInstallationWhoseLinkWasOpenedCanConfirmTheInviteAutomatically() async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        let other = try await enrollAnotherInstallation(of: phones.alice)
        let pair = try await other.directory().activePair()
        let store = EncryptionInvitationStore(other.storage)
        let token = try store.share(
            id: invitation.token.id, code: invitation.token.code, expiresAt: invitation.token.expiresAt,
            accountHash: pair.own.transcript.transcriptHash
        )
        try #require(try await other.resolve().state.waitingForInviteProposal)
        _ = try await phones.bob.resolve()
        let proposal = try #require(await phones.server.state.epochs.first)
        #expect(try proposal.signedWith(invitation.token.credential))
        #expect(try !proposal.signedWith(token.credential))

        let manual = try await other.resolve()
        guard case .verify = manual.state.phase else { throw RestoreError.unexpected }
        #expect(manual.state.automaticCheck == nil && manual.session?.identity.epochID == nil)
        #expect(try store.claim(token.id) == nil)
        #expect(await phones.server.attempts == [.propose])

        let issuer = try await phones.alice.resolve()
        #expect(issuer.state.checkedPair?.method == .invitation)
        #expect(issuer.session?.identity.epochID == proposal.id)
        #expect(try await phones.bob.ready().identity.epochID == proposal.id)
        #expect(await phones.server.attempts == [.propose, .accept])
    }

    @Test(arguments: [true, false])
    func aLockedJoinerWaitsForUnlockBeforeProposing(reservation: Bool) async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        let phone = phones.bob
        let storage = InvitationStorage(phone.storage)
        let vault = EncryptionVault(user: phone.user, storage: storage)
        let client = EncryptionCoordinator(vault: vault, remote: phone)
        let pair = try await phone.directory().activePair()
        if reservation {
            try #require(try invitation.received.credential(invitation.route, pair: pair) != nil)
            storage.lockInvitationWrites(true)
        } else {
            let bearers = try storage.invitationNames().filter(EncryptionInvitationStore.isBearer)
            try #require(!bearers.isEmpty)
            storage.block(bearers)
        }

        let blocked = try await client.resolve()
        guard case .awaitingConfirmation = blocked.state.phase else { throw RestoreError.unexpected }
        #expect(blocked.state.automaticCheck == .invitation && !blocked.state.waitingForInviteProposal)
        #expect(blocked.state.checkedPair == nil && blocked.verifiedDirectory == nil)
        #expect(blocked.session?.identity.epochID == nil)
        #expect(try invitation.received.claim(invitation.token.id) == nil)
        #expect(try EncryptionPin.highest(vault.pins(), for: pair.coupleID) == nil)
        #expect(await phones.server.attempts.isEmpty)

        storage.block([])
        storage.lockInvitationWrites(false)
        _ = try await client.resolve()
        let peer = try await phones.alice.ready()
        let confirmed = try await client.resolve()
        #expect(confirmed.state.checkedPair?.method == .invitation)
        #expect(confirmed.session?.identity.epochID == peer.identity.epochID)
        #expect(await phones.server.attempts == [.propose, .accept])
    }

    nonisolated enum ClaimDamage: CaseIterable, Sendable { case missing, malformed, differentSignature }

    @Test(arguments: ClaimDamage.allCases, [true, false])
    func aLostReplyNeedsAnIntactClaimForAutomaticTrust(damage: ClaimDamage, inviter: Bool) async throws {
        let invitation = try await Invitation()
        let phones = invitation.phones
        if inviter { _ = try await phones.bob.resolve() }
        let phone = inviter ? phones.alice : phones.bob
        let storage = InvitationStorage(phone.storage)
        let store = EncryptionInvitationStore(storage)
        let pair = try await phone.directory().activePair()
        try #require(try store.credential(invitation.route, pair: pair) != nil)
        let before = try storage.invitationNames()
        var interrupted = phone
        interrupted.losesProposalReply = !inviter
        interrupted.losesAcceptanceReply = inviter
        await #expect(throws: URLError.self) { try await interrupted.resolve() }

        let epoch = try #require(await phones.server.state.epochs.first)
        try #require((epoch.acceptedBy != nil) == inviter)
        var claim = try #require(try store.claim(invitation.token.id))
        try #require(claim.id == epoch.id)
        let name = try #require(try storage.invitationNames().subtracting(before).first)
        switch damage {
        case .missing:
            try storage.removePrivateInvitationItem(named: name)
        case .malformed:
            try storage.insert(Data([0]), name: name, synchronized: false)
        case .differentSignature:
            try storage.removePrivateInvitationItem(named: name)
            claim.signature = Data([0])
            try store.reserve(claim, for: invitation.token.credential)
        }

        let manual = try await phone.resolve()
        guard case .verify = manual.state.phase else { throw RestoreError.unexpected }
        #expect(manual.state.automaticCheck == nil && manual.state.checkedPair == nil)
        #expect(manual.session?.identity.epochID == nil && manual.verifiedDirectory == nil)
        let vault = EncryptionVault(user: phone.user, storage: storage)
        #expect(try EncryptionPin.highest(vault.pins(), for: pair.coupleID) == nil)
        #expect(await phones.server.attempts == (inviter ? [.propose, .accept] : [.propose]))
    }
}

private nonisolated final class InvitationStorage: EncryptionStorage, PrivateInvitationRemoving {
    private let base: LifecycleStore
    private let locked = Mutex<Set<String>>([])
    private let retained = Mutex<String?>(nil)
    private let writesLocked = Mutex(false)
    private let failure: EncryptionInvitationLifecycleTests.Failure?

    init(_ base: LifecycleStore, failure: EncryptionInvitationLifecycleTests.Failure? = nil) {
        self.base = base
        self.failure = failure
    }

    func lockInvitationWrites(_ locked: Bool) { writesLocked.withLock { $0 = locked } }

    func block(_ names: Set<String>) { locked.withLock { $0 = names } }

    func refuseRemoval(of name: String?) { retained.withLock { $0 = name } }

    func names(synchronized: Bool) throws -> [String] {
        try base.names(synchronized: synchronized).sorted()
    }

    func invitationNames() throws -> Set<String> {
        Set(try names(synchronized: false).filter(EncryptionInvitationStore.isCredential))
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        if locked.withLock({ $0.contains(name) }) {
            throw EncryptionKeychain.failure(errSecInteractionNotAllowed, for: name)
        }
        if failure == .bearer, EncryptionInvitationStore.isBearer(name) {
            throw EncryptionKeychain.failure(errSecDecode, for: name)
        }
        return try base.read(name, synchronized: synchronized)
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        if EncryptionInvitationStore.isCredential(name) {
            if writesLocked.withLock({ $0 }) {
                throw EncryptionKeychain.failure(errSecInteractionNotAllowed, for: name)
            }
            if failure == .lostObservation { return }
            if failure == .reservation { throw EncryptionKeychain.failure(errSecAuthFailed, for: name) }
        }
        try base.insert(value, name: name, synchronized: synchronized)
    }

    func removePrivateInvitationItem(named name: String) throws {
        if retained.withLock({ $0 == name }) { throw ContentProtectionError.locked }
        try base.removePrivateInvitationItem(named: name)
    }

    func expire(_ names: Set<String>) throws {
        for name in names {
            let data = try #require(try read(name, synchronized: false))
            var fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            fields["expiresAt"] = Date.distantPast.timeIntervalSinceReferenceDate
            try insert(JSONSerialization.data(withJSONObject: fields), name: name, synchronized: false)
        }
    }
}
