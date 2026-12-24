import CryptoKit
import Foundation

extension EncryptionCoordinator {
    package func recovery(_ directory: EncryptionDirectory) throws -> EncryptionResolution {
        let available: Bool
        if let partner = directory.partner, try partner.current() != nil {
            let pair = try directory.activePair()
            available = pair.active?.acceptedBy != nil
        } else {
            available = false
        }
        var state = EncryptionAccessState(phase: .recovery(partnerAvailable: available))
        state.declinedRequest = declinedRequest
        if let head = try directory.account.current() {
            let pins = try vault.pins()
            state.keyWasReplaced = pins.contains { $0.user == vault.user && $0.generation < head.generation }
            state.earlierKey = earlierAccess(in: directory.account, endpoint: nil)?.offer
        }
        return EncryptionResolution(state)
    }

    package func request(_ scope: RecoveryScope, directory: EncryptionDirectory) async throws -> EncryptionResolution {
        guard let owner = try directory.account.current(), pending == nil else {
            throw ContentProtectionError.unverified
        }
        let keys: InstallationKeys
        let proposed: PersonalArchive?
        let issuer: EncryptionAccount
        switch scope {
        case .personal:
            guard try localEndpoint(owner) == nil else { throw ContentProtectionError.wrongContext }
            keys = InstallationKeys()
            issuer = owner
            proposed = nil
        case .released:
            guard try localEndpoint(owner) == nil else { throw ContentProtectionError.wrongContext }
            keys = InstallationKeys()
            let pair = try directory.activePair()
            guard pair.active?.acceptedBy != nil else { throw ContentProtectionError.unverified }
            issuer = pair.peer
            proposed = try PersonalArchive.fresh(userID: vault.user, replacing: owner)
        case .history:
            keys = try await historyRequester(owner, directory: directory)
            issuer = try directory.activePair().peer
            proposed = nil
        }
        let code = TransferCode()
        let proposal = try DeviceProposal(
            installation: keys, for: proposed?.account ?? owner, scope: scope, code: code,
            owner: owner, approver: issuer, pair: scope == .personal ? nil : directory.activePair()
        )
        let challenge = try await remote.request(proposal)
        let waiting = Pending(
            request: challenge, code: code, keys: keys, proposed: proposed, approver: issuer, owner: owner
        )
        try validate(waiting, proposal: proposal, directory: directory)
        let result = try pendingState(waiting)
        pending = waiting
        return result
    }

    private func historyRequester(
        _ owner: EncryptionAccount, directory: EncryptionDirectory
    ) async throws -> InstallationKeys {
        guard let endpoint = try localEndpoint(owner),
              try await verified(directory, endpoint: endpoint).state.canAskForEarlierHistory else {
            throw ContentProtectionError.unverified
        }
        return endpoint.keys
    }

    private func validate(
        _ waiting: Pending, proposal: DeviceProposal, directory: EncryptionDirectory
    ) throws {
        let challenge = waiting.request
        try challenge.validateProposal(waiting.keys, owner: waiting.owner, expectedScope: proposal.scope)
        try waiting.code.validate(challenge, under: waiting.approver)
        guard proposal.device == challenge.device, challenge.approval == nil, challenge.approvedBy == nil else {
            throw ContentProtectionError.wrongContext
        }
        if proposal.scope != .personal {
            let pair = try directory.activePair()
            guard challenge.coupleID == pair.coupleID, challenge.epochID == pair.active?.id else {
                throw ContentProtectionError.wrongContext
            }
        }
    }

    private func pendingState(_ waiting: Pending) throws -> EncryptionResolution {
        let request = waiting.request
        let code = waiting.code.display
        let phase = try EncryptionAccessState.Phase.request(
            code: code, expires: request.expiration, scope: request.scope
        )
        return EncryptionResolution(.init(phase: phase))
    }

    func process(_ waiting: Pending, directory: EncryptionDirectory) async throws -> EncryptionResolution {
        if waiting.request.scope == .released, try localEndpoint(waiting.owner) != nil {
            // iCloud may have finished synchronizing after the request was
            // made. Keep the personal archive even if the partner already approved.
            pending = nil
            try? await remote.decline(waiting.request.id)
            return try await unlock(fetch(), allowEnrollment: true)
        }
        let id = waiting.request.id
        let receipt: EncryptionRequest
        do {
            // A decline wins over an expiry, so a no that came just before
            // the code ran out still reads as a no.
            guard !directory.declined(id), try waiting.request.expiration > .now else {
                throw ContentProtectionError.expired
            }
            receipt = try await remote.fetchRequest(id)
        } catch ContentProtectionError.expired {
            if waiting.staged != nil { try vault.stopApproval(id) }
            // The final write may have committed before the network went away.
            // A missing request proves nothing. Re-open only what the current
            // directory, installation certificate and local keys authenticate.
            pending = nil
            noteDecline(of: waiting.request, in: directory)
            let latest = try await fetch()
            noteDecline(of: waiting.request, in: latest)
            return try await unlock(latest, allowEnrollment: false)
        }
        guard try receipt.transcript == waiting.request.transcript,
              try directory.account.current()?.transcript == waiting.owner.transcript else {
            throw ContentProtectionError.wrongContext
        }
        guard receipt.approval != nil else { return try pendingState(waiting) }
        let isPersonal = receipt.scope == .personal
        guard let issuer = isPersonal ? directory.account : directory.partner,
              try issuer.current()?.transcript == waiting.approver.transcript else {
            throw ContentProtectionError.wrongContext
        }
        let bytes = try receipt.unwrap(
            with: waiting.keys, approver: issuer, original: waiting.request, code: waiting.code
        )
        try await complete(bytes, receipt: receipt, directory: directory, waiting: waiting)
        let latest = try await fetch()
        let retained = try receipt.scope == .released &&
            latest.account.current()?.transcript == waiting.owner.transcript
        return try await unlock(latest, allowEnrollment: retained)
    }

    /// The server refuses a declined request like an expired one. Only the
    /// directory tells them apart. A history request has no recovery screen.
    private func noteDecline(of request: EncryptionRequest, in directory: EncryptionDirectory) {
        guard request.scope != .history, directory.declined(request.id) else { return }
        declinedRequest = request.scope
    }

    private func acceptTransfer(
        _ bytes: Data, receipt: EncryptionRequest, directory: EncryptionDirectory, waiting: Pending
    ) async throws {
        let transfer = try JSONDecoder().decode(PersonalTransfer.self, from: bytes)
        guard transfer.secret.count == 32 else { throw ContentProtectionError.malformed }
        let secret = SymmetricKey(data: transfer.secret)
        let archive = try PersonalArchive.recover(waiting.owner, userID: vault.user, secret: secret)
        for pin in try EncryptionPin.highWater(transfer.pins, owner: waiting.owner) {
            try vault.record(pin, synchronize: false)
        }
        if try directory.account.requiresRenewal(waiting.owner) {
            // Keep the approved personal recovery across a relaunch. No
            // other device is touched until its owner confirms removal.
            try stage(archive, keys: waiting.keys, secret: secret)
            pending = nil
            try? await remote.decline(waiting.request.id)
        } else {
            try await enroll(receipt, archive: archive, keys: waiting.keys, secret: secret)
        }
    }

    private func complete(
        _ bytes: Data, receipt: EncryptionRequest, directory: EncryptionDirectory, waiting: Pending
    ) async throws {
        switch receipt.scope {
        case .history:
            try await acceptHistory(bytes, request: receipt, directory: directory, waiting: waiting)
            pending = nil
        case .personal:
            try await acceptTransfer(bytes, receipt: receipt, directory: directory, waiting: waiting)
        case .released:
            guard let proposed = waiting.proposed else { throw ContentProtectionError.wrongContext }
            let history = try JSONDecoder().decode(ReleasedHistory.self, from: bytes)
            _ = try history.validated(for: receipt, directory: directory)
            if let grant = history.grant { _ = try await recoverItems(grant) }
            // Page downloads can span a Keychain change too.
            if try localEndpoint(waiting.owner) != nil {
                pending = nil
                try? await remote.decline(waiting.request.id)
                return
            }
            try await replace(
                waiting.owner, with: proposed.withReleasedHistory(history), keys: waiting.keys,
                reason: .released(receipt)
            )
        }
    }

    /// The local vault uses immutable, device-only entries. Re-creating a
    /// backup after a lost request would create a different key and signature.
    package func replacement(
        _ old: EncryptionAccount, archive: PersonalArchive, keys: InstallationKeys, reason: VaultReplacement.Reason
    ) throws -> (VaultReplacement, SymmetricKey) {
        var approved: Data?
        if case .released(let receipt) = reason {
            guard let signature = receipt.signature, pending?.request.id == receipt.id,
                  pending?.proposed?.account == archive.account else { throw ContentProtectionError.wrongContext }
            if let staged = pending?.staged {
                guard staged.signature == signature else { throw ContentProtectionError.conflictingRevision }
                return (staged.replacement, staged.secret)
            }
            approved = signature
        }
        let secret = SymmetricKey(size: .bits256)
        let change = try VaultReplacement(
            archive: archive, installation: keys, secret: secret, replacing: old, reason: reason
        )
        if let approved {
            pending?.staged = StagedReplacement(signature: approved, replacement: change, secret: secret)
        }
        return (change, secret)
    }

    func recoverItems(_ grant: HistoryGrant) async throws -> [String: SymmetricKey] {
        if let items = recoveredItems[grant.id] { return items }
        let keys = try await grant.recover(from: remote)
        recoveredItems[grant.id] = keys
        return keys
    }
}
