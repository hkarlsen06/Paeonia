import Foundation

nonisolated extension EncryptionPerson {
    /// A published head can advance past a known pin. It cannot fork below it.
    package func checkAncestry(_ pins: [EncryptionPin], allowMissingSuffix: Bool = false) throws {
        let head = try current()
        for pin in pins {
            guard pin.user == userID else { throw ContentProtectionError.wrongContext }
            if allowMissingSuffix && pin.generation > (head?.generation ?? 0) { continue }
            guard let row = accounts.first(where: { $0.generation == pin.generation }) else {
                throw ContentProtectionError.revoked
            }
            try pin.checkOwner(row)
        }
    }
}

extension EncryptionCoordinator {
    enum OwnerLookup {
        case current(EncryptionDirectory)
        case offer(EncryptionAccessState.Phase)
    }

    func restoreOwner(
        _ directory: EncryptionDirectory, pins: [EncryptionPin], action: EncryptionAction
    ) async throws -> OwnerLookup {
        try directory.account.checkAncestry(pins, allowMissingSuffix: true)
        let old = try directory.account.current()
        guard let head = pins.max(by: { $0.generation < $1.generation }),
              head.generation > (old?.generation ?? 0) else {
            if case .replaceDuringRepair = action { throw ContentProtectionError.staleRevision }
            return .current(directory)
        }
        let suffix = try vault.missingReceipts(after: directory.account, to: head, pins: pins)
        let offer = EncryptionAccessState.Repair(
            previous: old?.transcript.transcriptHash ?? "-", latest: head.accountHash
        )
        if let phase = try await repair(suffix, action: action, offer: offer) {
            return .offer(phase)
        }
        let repaired = try await fetch()
        try repaired.account.checkAncestry(pins)
        return .current(repaired)
    }

    private func repair(
        _ suffix: [VaultReceipt], action: EncryptionAction, offer: EncryptionAccessState.Repair
    ) async throws -> EncryptionAccessState.Phase? {
        try Task.checkCancellation()
        guard let record = suffix.last else { throw ContentProtectionError.missingKey }
        if let endpoint = try localEndpoint(record.account) {
            if case .replaceDuringRepair = action { throw ContentProtectionError.staleRevision }
            if suffix.count == 1, record.previousDevice == nil, ["create", "rotate"].contains(record.evidence.kind) {
                if case .repair = action { throw ContentProtectionError.staleRevision }
                try await record.republish(to: remote)
            } else {
                guard case .repair(let confirmed) = action else { return .repair(offer) }
                try offer.checkConfirmation(confirmed)
                try await remote.restoreArchives(VaultRestoration(records: suffix, archive: endpoint.archive))
            }
        } else {
            guard case .replaceDuringRepair(let confirmed) = action else { return .missingRepairKey(offer) }
            try offer.checkConfirmation(confirmed)
            try await replaceDuringRepair(record.account, after: suffix)
        }
        return nil
    }

    /// No current secret survives on this device. Retire the entire verified
    /// suffix and start fresh in one transaction. No missing generation can
    /// become usable in between, including the one visible in the snapshot.
    private func replaceDuringRepair(_ previous: EncryptionAccount, after suffix: [VaultReceipt]) async throws {
        let archive = try PersonalArchive.fresh(userID: vault.user, replacing: previous)
        let keys = InstallationKeys()
        let (change, secret) = try replacement(previous, archive: archive, keys: keys, reason: .abandon)
        let record = VaultReceipt(change)
        let repair = try VaultRestoration(records: suffix + [record], archive: archive)
        try await signOutOtherInstallations()
        try stage(archive, keys: keys, secret: secret)
        try vault.remember(record, synchronize: false)
        try Task.checkCancellation()
        try await remote.restoreArchives(repair)
        pending = nil
        try vault.recordReplacement(record)
    }

    func rememberOwner(_ owner: EncryptionPerson, cloud: Bool) throws {
        guard let head = try owner.current() else { throw ContentProtectionError.missingKey }
        if let receipt = try VaultReceipt(owner: owner) {
            if let id = receipt.evidence.previousDeviceID {
                try vault.keepWitness(owner.device(id), synchronize: cloud)
            }
            try vault.remember(receipt, synchronize: cloud)
        } else if let saved = try vault.receipt(head.transcript.transcriptHash) {
            try vault.remember(saved, synchronize: cloud)
        } else if try vault.createdHere(head) {
            try vault.remember(VaultReceipt(vault.prepareCreation()), synchronize: cloud)
        }
    }

    /// Restore the exact sequence of signed agreements from the pinned
    /// predecessor chain. No intermediate key becomes active again.
    func restoreEpochIfNeeded(
        _ directory: EncryptionDirectory, endpoint: Endpoint, pair: VerifiedPair, high: EncryptionPin?
    ) async throws -> EncryptionDirectory? {
        guard let high, let hash = high.epochHash, !high.ended,
              pair.peer.transcript.transcriptHash == high.partnerHash, let other = directory.partner else { return nil }
        guard try needsRepair(pair, hash: hash, high: high) else { return nil }
        let confirmed = try vault.savedEpoch(hash, accepted: true)
        guard var record = try confirmed ?? vault.savedEpoch(hash, accepted: false),
              record.transcript.transcriptHash == hash, record.id == high.epoch, record.coupleID == pair.coupleID,
              record.generation == high.epochNumber, record.endedAt == nil else { return nil }
        let ours = record.creatorID == vault.user
        let creator = ours ? directory.account : other
        let recipient = ours ? other : directory.account
        if confirmed != nil { try vault.supplyWitnesses(for: &record, creator: creator, recipient: recipient) }
        try record.verify(creator: creator, recipient: recipient, historical: false)
        _ = try record.open(archive: endpoint.archive, creator: creator)
        let history = try missingEpochs(before: record, directory: directory, pair: pair)
        try Task.checkCancellation()
        if confirmed != nil {
            try await remote.restore(EpochRestoration(record, installation: endpoint.keys, history: history))
        } else if ours && pair.active == nil && history.isEmpty {
            try await remote.propose(record)
        } else {
            return nil
        }
        let refreshed = try await fetch()
        try refreshed.account.checkAncestry(vault.pins())
        let restored = try refreshed.activePair()
        try high.checkPair(restored)
        guard confirmed == nil || restored.active?.acceptedBy != nil else { throw ContentProtectionError.revoked }
        return refreshed
    }

    private func needsRepair(_ pair: VerifiedPair, hash: String, high: EncryptionPin) throws -> Bool {
        guard let active = pair.active else { return pair.next <= high.epochNumber }
        guard active.acceptedBy == nil, active.transcript.transcriptHash == hash else { return false }
        guard active.acceptance == nil else { throw ContentProtectionError.invalidSignature }
        return true
    }

    private func missingEpochs(
        before head: RelationshipEpoch, directory: EncryptionDirectory, pair: VerifiedPair
    ) throws -> [RelationshipEpoch] {
        if let active = pair.active {
            guard active.signature == head.signature else { throw ContentProtectionError.invalidSignature }
            return []
        }
        guard let partner = directory.partner, head.generation >= pair.next,
              head.generation - pair.next <= 32 else { throw ContentProtectionError.revoked }
        var hash = head.predecessor
        var prior: [RelationshipEpoch] = []
        for number in stride(from: head.generation - 1, through: pair.next, by: -1) {
            guard var record = try vault.savedEpoch(hash, accepted: true) ?? vault.savedEpoch(hash, accepted: false)
            else { throw ContentProtectionError.missingKey }
            guard record.transcript.transcriptHash == hash, record.generation == number,
                  record.coupleID == pair.coupleID, record.endedAt == nil else { throw ContentProtectionError.revoked }
            let own = record.creatorID == vault.user
            let creator = own ? directory.account : partner
            let recipient = own ? partner : directory.account
            try vault.supplyWitnesses(for: &record, creator: creator, recipient: recipient)
            try record.verify(creator: creator, recipient: recipient, historical: true)
            prior.append(record)
            hash = record.predecessor
        }
        guard hash == pair.predecessor else { throw ContentProtectionError.revoked }
        return prior.reversed()
    }
}
