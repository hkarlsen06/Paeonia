#if DEBUG && targetEnvironment(simulator)
import Foundation
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

extension EncryptedReviewJourneyTests {
    private struct CapturedInvite {
        let pending: PendingJoinInvite
        let slot: UUID?
    }

    func rehearsePrivate(
        _ pair: SimulatorProof, invitation: SimulatorProof.AutomaticInvite, marker: String, files: URL,
        exchanging: Bool = true
    ) async throws {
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
        let couple = try await pairPrivately(first, second, invitation: invitation)
        // The hosted service gets profiles and keys, never shared content.
        guard exchanging else { return try await checkRepeatGuide(first, second) }
        try first.leave()
        guard second.access.canOpen(user: second.user, couple: couple) else { throw Failure.lock }
        try await exchange(first, second, in: couple, marker: marker, files: files)
    }

    /// Pairs two installations through an invitation that only `first` and `second` see.
    func pairPrivately(
        _ first: Tester, _ second: Tester, invitation: SimulatorProof.AutomaticInvite
    ) async throws -> UUID {
        let inbox = try isolatedStore(user: UUID())
        defer { inbox.clean() }

        try await first.create()
        let invite = try await RemotePairingService(gateway: first.pairing).createInvite(
            operation: first.next(), expiresAt: .now.addingTimeInterval(600)
        )
        let captured: CapturedInvite
        switch invitation {
        case .link: captured = try capture(invite, from: first, in: inbox)
        case .typed: captured = try await enterCode(invite, from: first, in: inbox)
        }
        try checkStorage(first.store, holdsInvite: true)
        try checkStorage(inbox, holdsInvite: true)
        try await second.create()
        try await approve(captured, on: second, inbox: inbox, inviter: first.user, inviteID: invite.id)
        return try await authenticate(first, second, inviteID: invite.id, slot: captured.slot)
    }

    private func isolatedStore(user: UUID) throws -> JourneyStore {
        guard let namespace = URL(string: "https://\(UUID().encryptionID).invalid/") else { throw Failure.handoff }
        return try JourneyStore(user, namespace, UUID())
    }

    func isolatedTester(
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
    ) throws -> CapturedInvite {
        let hash = try first.client.encryption.invitationOwner(first.user, online: false)
        let credential = try EncryptionInvitationStore(first.store).share(
            id: invite.id, code: invite.code, expiresAt: invite.expiresAt, accountHash: hash
        )
        let message = try PairingInviteActionCluster.message(.pairingInviteShareMessage, url: credential.url)
        guard let link = try? PairingInviteCode.pastedLink(in: message),
              let code = PairingJoinURL.inviteCode(from: link),
              code == invite.code, invite.joinURL.fragment() == nil else { throw Failure.stage("share") }
        let reference = try EncryptionInvitationStore(inbox).capture(PrivatePairingInvitation(url: link))
        guard let pending = PendingJoinInvite(code: code, reference: reference) else { throw Failure.stage("paste") }
        return CapturedInvite(pending: pending, slot: nil)
    }

    /// The first group alone must never trigger a lookup as the user types.
    private func enterCode(
        _ invite: PairingInvite, from first: Tester, in inbox: JourneyStore
    ) async throws -> CapturedInvite {
        let (issued, slot) = try await issue(invite, from: first)
        return try enter(issued, slot: slot, in: inbox)
    }

    /// The tester takes a note of the two groups, then signs out. Only
    /// the typed characters can cross this boundary, just as in the guide.
    func handOffCode(
        _ invite: PairingInvite, from first: Tester, to second: Tester, inbox: JourneyStore
    ) async throws -> UUID {
        let (issued, slot) = try await issue(invite, from: first)
        try checkStorage(first.store, holdsInvite: true)
        try first.leave()
        try checkStorage(first.store, holdsInvite: false)
        try checkStorage(inbox, holdsInvite: false)
        try await second.create()
        let captured = try enter(issued, slot: slot, in: inbox)
        try await approve(captured, on: second, inbox: inbox, inviter: first.user, inviteID: invite.id)
        await second.access.perform(.refresh)
        let directory = try await EncryptionGateway(client: second.client).directory()
        guard let couple = directory.coupleID, directory.privateInvite?.typed?.offer != nil,
              directory.privateInvite?.typed?.reply == nil, second.access.state.waitingForTypedReply else {
            throw Failure.stage("typed handoff")
        }
        return couple
    }

    private func issue(
        _ invite: PairingInvite, from first: Tester
    ) async throws -> (TypedInvitation.Code, TypedInvitation.Registration) {
        let request = try first.client.encryption.invitationRegistration(invite.id, owner: first.user)
        let slot: TypedInvitation.Registration = try await first.client.mutation("typedInvites:register", args: request)
        let preview = EncryptionInvitationStore.Preview(
            id: invite.id, code: invite.code, expiresAt: invite.expiresAt, inviterID: first.user
        )
        let binding = try TypedInvitation.Binding(
            preview, slot: slot.id, device: request.deviceID,
            ownerHash: first.client.encryption.invitationOwner(first.user, online: true), role: .inviter
        )
        let local = TypedInvitationStore(store: EncryptionInvitationStore(first.store))
        return try (local.issue(binding, locator: slot.locator), slot)
    }

    private func enter(
        _ issued: TypedInvitation.Code, slot: TypedInvitation.Registration, in inbox: JourneyStore
    ) throws -> CapturedInvite {
        let saved = EncryptionInvitationStore(inbox)
        var editor = PairingCodeInput(capture: { text in
            let code = try TypedInvitation.Code(text)
            let reference = try TypedInvitationStore(store: saved).capture(code)
            guard let pending = PendingJoinInvite(code: code.locator, reference: reference) else {
                throw Failure.stage("typed capture")
            }
            return pending
        }, discard: { invite in
            if let reference = invite.reference { try? saved.discard(reference) }
        })
        guard editor.edit(issued.locator), editor.completeInvite == nil,
              editor.edit(issued.display), let pending = editor.completeInvite,
              pending.code == slot.locator, pending.reference != nil else { throw Failure.stage("typed entry") }
        return CapturedInvite(pending: pending, slot: slot.id)
    }

    private func joinModel(
        _ second: Tester, reading saved: EncryptionInvitationStore, inviter: UUID
    ) -> PairingJoinViewModel {
        let local = EncryptionInvitationStore(second.store)
        return PairingJoinViewModel(
            pairingService: RemotePairingService(gateway: second.pairing),
            operationProvider: StaticPairingOperationProvider(operation: second.next()),
            retire: { id, _ in try? local.discard(id) }
        ) { reference, code, owner, preview in
            guard owner == second.user.encryptionID, preview.inviterUserID == inviter,
                  !preview.canRestore, !preview.restoreRequested else { throw Failure.stage("invitation owner") }
            let snapshot = EncryptionInvitationStore.Preview(
                id: preview.inviteID, code: code, expiresAt: preview.expiresAt, inviterID: preview.inviterUserID
            )
            let hash = try second.client.encryption.invitationOwner(second.user, online: true)
            if let slot = preview.typedID {
                let entry = try TypedInvitationStore(store: saved).incoming(reference)
                guard entry.locator == code else { throw Failure.stage("typed locator") }
                let binding = try TypedInvitation.Binding(
                    snapshot, slot: slot, device: second.client.encryption.requireOnlineIdentity().deviceID,
                    ownerHash: hash, role: .joiner
                )
                try TypedInvitationStore(store: local).stage(entry, binding: binding)
                return snapshot.id
            }
            let credential = try saved.incoming(reference)
            try local.stage(credential, preview: snapshot, accountHash: hash)
            return credential.id
        }
    }

    private func approve(
        _ captured: CapturedInvite, on second: Tester, inbox: JourneyStore, inviter: UUID, inviteID: UUID
    ) async throws {
        let saved = EncryptionInvitationStore(inbox)
        let model = joinModel(second, reading: saved, inviter: inviter)
        let owner = second.user.encryptionID
        let pending = captured.pending
        guard let reference = pending.reference,
              await model.checkCode(pending.code, currentUserID: owner, reference: pending.reference),
              let preview = model.preview(for: pending.code), preview.inviteID == inviteID,
              preview.inviterUserID == inviter, preview.typedID == captured.slot else {
            throw Failure.stage("private preview")
        }
        try checkStorage(second.store, holdsInvite: false)
        guard await model.acceptCheckedInvite(pending, ownerID: owner, preview: preview),
              !model.isWaitingForPartner else { throw Failure.stage("private join") }
        try checkStorage(second.store, holdsInvite: true)
        try saved.discard(reference)
        try checkStorage(inbox, holdsInvite: false)
    }

    private func authenticate(_ first: Tester, _ second: Tester, inviteID: UUID, slot: UUID?) async throws -> UUID {
        // The inviter can see the new couple before the joiner's proposal.
        // Neither installation may use the shared key until both have signed.
        await first.access.perform(.refresh)
        guard first.access.state.waitingForInviteProposal,
              first.access.state.automaticCheck == .invitation,
              first.access.activeIdentity?.epochID == nil else { throw Failure.stage("await private proposal") }
        if let slot { try await exchangePackets(first, second, slot: slot) }
        await second.access.perform(.refresh)
        guard case .awaitingConfirmation = second.access.state.phase,
              second.access.state.automaticCheck == .invitation,
              second.access.activeIdentity?.epochID == nil,
              try EncryptionInvitationStore(second.store).claim(inviteID) != nil else {
            throw Failure.stage("private proposal")
        }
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

    /// Each refresh reads the live directory and sends any next signed packet.
    /// The test never passes packets from one client to the other.
    private func exchangePackets(_ first: Tester, _ second: Tester, slot: UUID) async throws {
        // Offer, reply, then confirmation. The shared content key still doesn't exist.
        for (index, sender) in [second, first, second].enumerated() {
            guard await sender.access.perform(.refresh) == nil,
                  case .awaitingConfirmation = sender.access.state.phase,
                  sender.access.state.automaticCheck == .invitation else { throw Failure.stage("typed exchange") }
            let directory = try await EncryptionGateway(client: sender.client).directory()
            guard let route = directory.privateInvite?.typed, route.id == slot, route.failed != true,
                  route.offer != nil, (route.reply != nil) == (index > 0),
                  (route.confirmation != nil) == (index == 2), directory.epochs.isEmpty else {
                throw Failure.stage("typed directory")
            }
            for tester in [first, second] {
                guard !tester.access.canOpen(user: tester.user, couple: directory.coupleID),
                      tester.access.activeIdentity?.epochID == nil, tester.access.state.checkedPair == nil else {
                    throw Failure.stage("early typed access")
                }
            }
        }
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
