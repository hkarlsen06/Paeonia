#if DEBUG && targetEnvironment(simulator)
import Foundation
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

extension EncryptedReviewJourneyTests {
    func rehearsePrivate(_ pair: SimulatorProof, marker: String, files: URL) async throws {
        let first = try isolatedTester(pair.first, name: "First " + marker, host: pair.host, files: files)
        defer {
            first.client.encryption.lock()
            first.store.clean()
        }
        let second = try isolatedTester(pair.second, name: "Second " + marker, host: pair.host, files: files)
        defer {
            second.client.encryption.lock()
            second.store.clean()
        }
        let inbox = try isolatedStore(user: UUID())
        defer { inbox.clean() }

        try await first.create()
        let invite = try await RemotePairingService(gateway: first.pairing).createInvite(
            operation: first.next(), expiresAt: .now.addingTimeInterval(600)
        )
        let pending = try capture(invite, from: first, in: inbox)
        try await second.create()
        try await approve(pending, on: second, inbox: inbox, inviter: first.user, inviteID: invite.id)
        let couple = try await authenticate(first, second, inviteID: invite.id)
        try first.leave()
        guard second.access.canOpen(user: second.user, couple: couple) else { throw Failure.lock }
        try await exchange(first, second, in: couple, marker: marker, files: files)
    }

    private func isolatedStore(user: UUID) throws -> JourneyStore {
        guard let namespace = URL(string: "https://\(UUID().encryptionID).invalid/") else { throw Failure.handoff }
        return try JourneyStore(user, namespace, UUID())
    }

    private func isolatedTester(
        _ login: SimulatorProof.Login, name: String, host: URL, files: URL
    ) throws -> Tester {
        guard login.local.isEmpty, login.cloud.isEmpty else { throw Failure.handoff }
        return try Tester(
            user: login.id, name: name,
            client: PaeoniaConvexClient(deploymentURL: host, encryption: .inMemory()) { login.token },
            store: isolatedStore(user: login.id),
            approvals: OfflineApprovalStore(in: files.appending(path: login.id.encryptionID))
        )
    }

    /// The receiver gets the share sheet's whole text before signing in.
    /// Use a disposable inbox in place of the installed app's own Keychain.
    private func capture(
        _ invite: PairingInvite, from first: Tester, in inbox: JourneyStore
    ) throws -> PendingJoinInvite {
        let hash = try first.client.encryption.invitationOwner(first.user, online: false)
        let credential = try EncryptionInvitationStore(first.store).share(
            id: invite.id, code: invite.code, expiresAt: invite.expiresAt, accountHash: hash
        )
        let message = try PairingInviteActionCluster.message(.pairingInviteShareMessage, url: credential.url)
        guard let link = PairingInviteCode.joinLink(in: message), let code = PairingJoinURL.inviteCode(from: link),
              code == invite.code, invite.joinURL.fragment() == nil else { throw Failure.stage("share") }
        let reference = try EncryptionInvitationStore(inbox).capture(PrivatePairingInvitation(url: link))
        guard let pending = PendingJoinInvite(code: code, reference: reference) else { throw Failure.stage("paste") }
        try checkStorage(first.store, holdsInvite: true)
        try checkStorage(inbox, holdsInvite: true)
        return pending
    }

    private func approve(
        _ pending: PendingJoinInvite, on second: Tester, inbox: JourneyStore, inviter: UUID, inviteID: UUID
    ) async throws {
        let saved = EncryptionInvitationStore(inbox)
        let local = EncryptionInvitationStore(second.store)
        let model = PairingJoinViewModel(
            pairingService: RemotePairingService(gateway: second.pairing),
            operationProvider: StaticPairingOperationProvider(operation: second.next()),
            retire: { id, _ in try? local.discard(id) }
        ) { reference, code, owner, preview in
            guard owner == second.user.encryptionID, preview.inviterUserID == inviter,
                  !preview.canRestore, !preview.restoreRequested else { throw Failure.stage("invitation owner") }
            let credential = try saved.incoming(reference)
            let snapshot = EncryptionInvitationStore.Preview(
                id: preview.inviteID, code: code, expiresAt: preview.expiresAt, inviterID: preview.inviterUserID
            )
            let hash = try second.client.encryption.invitationOwner(second.user, online: true)
            try local.stage(credential, preview: snapshot, accountHash: hash)
            return credential.id
        }
        let owner = second.user.encryptionID
        guard let reference = pending.reference, await model.checkCode(pending.code, currentUserID: owner),
              let preview = model.preview(for: pending.code), preview.inviteID == inviteID,
              preview.inviterUserID == inviter else { throw Failure.stage("private preview") }
        try checkStorage(second.store, holdsInvite: false)
        guard await model.acceptCheckedInvite(pending, ownerID: owner, preview: preview),
              !model.isWaitingForPartner else { throw Failure.stage("private join") }
        try checkStorage(second.store, holdsInvite: true)
        try saved.discard(reference)
        try checkStorage(inbox, holdsInvite: false)
    }

    private func authenticate(_ first: Tester, _ second: Tester, inviteID: UUID) async throws -> UUID {
        // The inviter can see the new couple before the joiner's proposal.
        // Neither installation may use the shared key until both have signed.
        await first.access.perform(.refresh)
        guard first.access.state.waitingForInviteProposal,
              first.access.state.automaticCheck == .invitation,
              first.access.activeIdentity?.epochID == nil else { throw Failure.stage("await private proposal") }
        await second.access.perform(.refresh)
        guard case .awaitingConfirmation = second.access.state.phase,
              second.access.state.automaticCheck == .invitation,
              second.access.activeIdentity?.epochID == nil else { throw Failure.stage("private proposal") }
        await first.access.perform(.refresh)
        await second.access.perform(.refresh)
        let left = try first.client.encryption.requireOnlineIdentity()
        let right = try second.client.encryption.requireOnlineIdentity()
        guard let couple = left.coupleID, right.coupleID == couple,
              left.partnerID == second.user, right.partnerID == first.user, left.deviceID != right.deviceID,
              let epoch = left.epochID, right.epochID == epoch else { throw Failure.membership }
        for tester in [first, second] {
            guard tester.access.state.phase == .ready, tester.access.state.checkedPair?.method == .invitation,
                  try EncryptionInvitationStore(tester.store).claim(inviteID)?.id == epoch else {
                throw Failure.stage("private confirmation")
            }
            try checkStorage(tester.store, holdsInvite: false)
            try await tester.requirePair(couple)
        }
        return couple
    }

    private func checkStorage(_ store: JourneyStore, holdsInvite: Bool) throws {
        let local = try store.names(synchronized: false)
        let synced = try store.names(synchronized: true)
        guard !synced.contains(where: EncryptionInvitationStore.isCredential),
              local.filter(EncryptionInvitationStore.isBearer).count == (holdsInvite ? 1 : 0) else {
            throw Failure.persistence
        }
    }
}
#endif
