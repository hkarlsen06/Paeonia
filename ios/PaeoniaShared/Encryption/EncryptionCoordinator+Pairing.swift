import CryptoKit
import Foundation

extension EncryptionCoordinator {
    /// The access model serializes this local decision with all other
    /// actions. Write before promising that sharing will stay paused.
    nonisolated func requireManualCheck(_ scope: EncryptionAccessState.VerificationScope) throws {
        try vault.put(Data([1]), at: scope.manualCheckKey)
    }

    func verified(
        _ directory: EncryptionDirectory, endpoint: Endpoint, allowAutomatic: Bool = true
    ) async throws -> EncryptionResolution {
        let remembered = try vault.pins()
        let pins = try authenticateOwner(directory, endpoint: endpoint, remembered: remembered)
        var state = presentation(directory, endpoint: endpoint)
        if !endpoint.cloud, replacedHere(directory.account, endpoint: endpoint) {
            let device = endpoint.keys.id
            state.rotationRecovery = vault.deferredCloudRecovery(for: device) ? .later(device) : .offer(device)
        }
        state.earlierKey = earlierAccess(in: directory.account, endpoint: endpoint)?.offer
        guard directory.coupleID != nil else {
            recoveredItems.removeAll()
            let session = try personalSession(directory, endpoint)
            return EncryptionResolution(state, session: session, verifiedDirectory: directory)
        }
        var waiting = state
        guard let partner = directory.partner, try partner.current() != nil else {
            waiting.phase = .waitingForPartner
            return try EncryptionResolution(waiting, session: personalSession(directory, endpoint))
        }
        return try await resolvePair(
            directory, endpoint: endpoint, state: state,
            history: CheckHistory(all: remembered, current: pins), allowAutomatic: allowAutomatic
        )
    }

    private struct CheckHistory {
        let all: [EncryptionPin]
        let current: [EncryptionPin]
    }

    private func resolvePair(
        _ directory: EncryptionDirectory, endpoint: Endpoint, state: EncryptionAccessState,
        history: CheckHistory, allowAutomatic: Bool
    ) async throws -> EncryptionResolution {
        var waiting = state
        let pair = try directory.activePair()
        let high = try EncryptionPin.highest(history.current, for: pair.coupleID)
        do {
            if let repaired = try await restoreEpochIfNeeded(directory, endpoint: endpoint, pair: pair, high: high) {
                return try await verified(repaired, endpoint: endpoint, allowAutomatic: allowAutomatic)
            }
        } catch ContentProtectionError.missingKey {
            // A pin can arrive ahead of its signed records through Keychain.
            waiting.phase = .recheckRelationship
            return try EncryptionResolution(waiting, session: personalSession(directory, endpoint))
        }
        guard let high, pair.active?.id == high.epoch else {
            return try await checkConnection(
                directory, endpoint: endpoint, state: state, history: history, allowAutomatic: allowAutomatic
            )
        }
        try high.checkPair(pair)
        let previous = history.all.filter { $0.epochNumber < high.epochNumber }
        let prior = try EncryptionPin.highest(previous, for: pair.coupleID)
        if pair.active?.acceptedBy != nil {
            let session = try await pairedSession(directory, pair: pair, endpoint: endpoint, pin: high)
            try waiting.showHistory(
                session, directory: directory, pair: pair, previous: prior, method: vault.checkLabel(for: high)
            )
            EncryptionInvitationStore(vault.storage).discardCompleted(
                for: pair.coupleID, route: directory.privateInvite
            )
            return EncryptionResolution(waiting, session: session, verifiedDirectory: directory)
        }
        waiting.phase = .awaitingConfirmation(code: try pair.code(from: vault.user))
        waiting.scannedHere = pair.active?.wasScanned(by: endpoint.keys.id) == true
        waiting.automaticCheck = vault.checkLabel(for: high)
        if waiting.automaticCheck == .invitation, directory.privateInvite == nil {
            waiting.automaticCheck = nil
        }
        waiting.change = .init(since: prior, in: pair)
        waiting.comparison = try .init(pair, directory: directory)
        waiting.verificationScope = waiting.comparison?.scope
        return try EncryptionResolution(waiting, session: personalSession(directory, endpoint))
    }

    private func checkConnection(
        _ directory: EncryptionDirectory, endpoint: Endpoint, state: EncryptionAccessState,
        history: CheckHistory, allowAutomatic: Bool
    ) async throws -> EncryptionResolution {
        var waiting = state
        let pair = try directory.activePair()
        guard try prepareForCheck(pair, endpoint: endpoint, history: history) else {
            waiting.phase = .recheckRelationship
            return try EncryptionResolution(waiting, session: personalSession(directory, endpoint))
        }
        let code = try pair.code(from: vault.user)
        let relay = remote as? any TypedInvitationRelay
        let local = AutomaticPartnerCheck.Local(vault: vault, pins: history.all, origin: relay?.invitationOrigin)
        let decision: AutomaticPartnerCheck.Decision = allowAutomatic
            ? AutomaticPartnerCheck.decision(directory, pair: pair, endpoint: endpoint, local: local) : .manual
        let waitForInvitation: Bool
        switch decision {
        case let .exchange(message):
            waitForInvitation = try await publish(message, through: relay)
        case .confirm(let check):
            do {
                try await confirm(.automatic(check), directory: directory, endpoint: endpoint)
                return try await verified(fetch(), endpoint: endpoint, allowAutomatic: false)
            } catch let failure as AutomaticPartnerCheck.InvitationReservationError {
                waitForInvitation = failure == .locked
            }
        case .waitForInvitation: waitForInvitation = true
        case .manual: waitForInvitation = false
        }
        if waitForInvitation {
            waiting.waitForInvitation(directory.privateInvite, pair: pair, code: code)
        } else {
            waiting.change = try .init(since: EncryptionPin.highest(history.all, for: pair.coupleID), in: pair)
            waiting.phase = .verify(code: code)
            waiting.needsOnlyTheirCode = pair.active?.creatorID == pair.peer.userID || pair.active?.acceptedBy != nil
        }
        waiting.comparison = try .init(pair, directory: directory)
        waiting.verificationScope = waiting.comparison?.scope
        return try EncryptionResolution(waiting, session: personalSession(directory, endpoint))
    }

    /// Progress arrives through the same live directory as a QR proposal.
    /// Never let a relay drive an unbounded refresh loop.
    private func publish(
        _ message: TypedInvitation.Message, through relay: (any TypedInvitationRelay)?
    ) async throws -> Bool {
        guard let relay else { throw ContentProtectionError.unverified }
        try Task.checkCancellation()
        do {
            try await relay.exchange(message)
        } catch {
            // A failed code always ends in the manual check, even when the
            // report can't be delivered. The next check sends it again.
            guard message.step == .fail, !(error is CancellationError) else { throw error }
        }
        return message.step != .fail
    }

    private func prepareForCheck(_ pair: VerifiedPair, endpoint: Endpoint, history: CheckHistory) throws -> Bool {
        guard let high = try EncryptionPin.highest(history.current, for: pair.coupleID) else { return true }
        do {
            try high.checkSuccessor(pair)
        } catch ContentProtectionError.revoked {
            // A retry can find a rewound directory, or the owner can rotate and recheck.
            return false
        }
        try vault.record(high.retired(), synchronize: endpoint.cloud)
        return true
    }

    private func personalSession(_ directory: EncryptionDirectory, _ endpoint: Endpoint) throws -> EncryptionSession {
        try directory.session(
            archive: endpoint.archive, installation: endpoint.keys, pin: EncryptionPin(owner: endpoint.archive.account)
        )
    }

    private func authenticateOwner(
        _ directory: EncryptionDirectory, endpoint: Endpoint, remembered: [EncryptionPin]
    ) throws -> [EncryptionPin] {
        try directory.verifiedOwner(endpoint.archive, installation: endpoint.keys)
        let owner = endpoint.archive.account
        let pins = try EncryptionPin.highWater(remembered, owner: owner)
        try rememberOwner(directory.account, cloud: endpoint.cloud)
        try vault.record(EncryptionPin(owner: owner), synchronize: endpoint.cloud)
        // A lost replacement response can interrupt recordReplacement after
        // the server committed. Finish publishing its rollback evidence from
        // the installing device, without syncing its new recovery secret.
        if !endpoint.cloud, owner.generation > 1,
           directory.account.installation?.deviceID == endpoint.keys.id,
           try vault.item(EncryptionPin(owner: owner).itemName, sync: true) == nil,
           let receipt = try vault.receipt(owner.transcript.transcriptHash) {
            do {
                try vault.recordReplacement(receipt)
            } catch ContentProtectionError.locked {
                // The verified local record survives. Retry on the next refresh.
            }
        }
        // A lost replacement response may leave the most recent accepted
        // check under the preceding account. Fence that head as well.
        for couple in Set(remembered.compactMap(\.couple)) where couple != directory.coupleID {
            guard let pin = try EncryptionPin.highest(remembered, for: couple), !pin.ended else { continue }
            try vault.record(pin.retired(), synchronize: endpoint.cloud)
        }
        // Record separation first, even if a private invitation is damaged.
        try EncryptionInvitationStore(vault.storage).retireAfterDeparture(keeping: directory.coupleID)
        return pins
    }

    private func pairedSession(
        _ directory: EncryptionDirectory, pair: VerifiedPair, endpoint: Endpoint, pin: EncryptionPin
    ) async throws -> EncryptionSession {
        guard let current = pair.active, current.acceptedBy != nil else { throw ContentProtectionError.unverified }
        let receipt = endpoint.archive.released
        let history = receipt?.coupleID == pair.coupleID ? receipt?.epochs ?? [:] : [:]
        var session = try directory.session(
            archive: endpoint.archive, installation: endpoint.keys, pin: pin,
            received: history.mapValues { .init(data: $0) }
        )
        // A trusted device transfer may supply only a pin. Save the whole
        // restorable prefix once on this installation, before the head.
        if try vault.item("receipt.accepted." + current.transcript.transcriptHash) == nil {
            try vault.rememberPredecessors(in: directory, synchronize: endpoint.cloud)
        }
        try vault.remember(current, in: directory, synchronize: endpoint.cloud)
        try await restoreApprovals(&session, directory: directory, original: receipt)
        return session
    }

    func verify(
        _ code: String, scan: PartnerScan? = nil, directory: EncryptionDirectory, endpoint: Endpoint
    ) async throws {
        let pair = try directory.activePair()
        try pair.confirm(code)
        try await confirm(.entered(code, scan), directory: directory, endpoint: endpoint)
    }

    private enum Confirmation {
        case entered(String, PartnerScan?)
        case automatic(AutomaticPartnerCheck)

        var method: EncryptionAccessState.AutomaticCheck? {
            if case let .automatic(check) = self { return check.method }
            return nil
        }
    }

    private func confirm(
        _ authorization: Confirmation, directory: EncryptionDirectory, endpoint: Endpoint
    ) async throws {
        let pair = try directory.activePair()
        let archive = endpoint.archive
        try requireContinuity(pair, archive: archive)
        try vault.rememberPredecessors(in: directory, synchronize: endpoint.cloud)
        let confirmed: RelationshipEpoch
        if let epoch = pair.active {
            confirmed = try await confirmExisting(epoch, authorization, directory: directory, endpoint: endpoint)
        } else {
            switch authorization {
            case let .entered(code, scan):
                confirmed = try RelationshipEpoch.propose(
                    pair, code: code, scan: scan, archive: archive, installation: endpoint.keys
                )
            case let .automatic(check):
                confirmed = try check.reserved ?? RelationshipEpoch.propose(
                    check, archive: archive, installation: endpoint.keys
                )
                try check.reserve(confirmed, vault: vault)
            }
            try await remote.propose(confirmed)
        }
        // A lost reply can leave our signed proposal on the server
        // without a local receipt. Keep it before pinning in every case.
        try vault.remember(confirmed, in: directory, synchronize: endpoint.cloud)
        let result = pair.active == nil ? VerifiedPair(
            coupleID: pair.coupleID, own: pair.own, peer: pair.peer, epochs: pair.epochs + [confirmed]
        ) : pair
        let pin = EncryptionPin(owner: archive.account, pair: result)
        try vault.rememberCheck(authorization.method, for: pin)
        try vault.record(pin, synchronize: endpoint.cloud)
    }

    private func confirmExisting(
        _ epoch: RelationshipEpoch, _ authorization: Confirmation,
        directory: EncryptionDirectory, endpoint: Endpoint
    ) async throws -> RelationshipEpoch {
        let archive = endpoint.archive
        if epoch.acceptedBy != nil {
            // A restored device with no synced pin checks both original
            // signatures and opens its own envelope before trusting the pair.
            _ = try directory.session(
                archive: archive, installation: endpoint.keys,
                pin: EncryptionPin(owner: archive.account, pair: directory.activePair())
            )
            return epoch
        }
        if epoch.creatorID == vault.user {
            try epoch.verify(creator: directory.account, recipient: peer(in: directory), historical: false)
            _ = try epoch.open(archive: archive, creator: directory.account)
            return epoch
        }
        let signature: Data
        switch authorization {
        case let .entered(code, _):
            signature = try epoch.confirming(directory, code: code, archive: archive, installation: endpoint.keys)
        case let .automatic(check):
            signature = try epoch.confirming(
                directory, automatic: check, archive: archive, installation: endpoint.keys
            )
            try check.reserve(epoch, vault: vault)
        }
        let acceptance = EpochAcceptance(id: epoch.id, deviceID: endpoint.keys.id, signature: signature)
        try await remote.accept(acceptance)
        var confirmed = epoch
        confirmed.acceptedBy = endpoint.keys.id
        confirmed.acceptance = signature
        return confirmed
    }

    private func requireContinuity(_ pair: VerifiedPair, archive: PersonalArchive) throws {
        let pins = try EncryptionPin.highWater(vault.pins(), owner: archive.account)
        let high = try EncryptionPin.highest(pins, for: pair.coupleID)
        if let high, high.epoch == pair.active?.id {
            try high.checkPair(pair)
        } else {
            try high?.checkSuccessor(pair)
        }
    }

    private func peer(in directory: EncryptionDirectory) throws -> EncryptionPerson {
        guard let partner = directory.partner else { throw ContentProtectionError.unverified }
        return partner
    }

    /// A fresh directory read may be the first indication that the change
    /// succeeded. Use the receipt for the verified head, never the last tap.
    private func replacedHere(_ owner: EncryptionPerson, endpoint: Endpoint) -> Bool {
        let account = endpoint.archive.account
        guard account.generation > 1 else { return false }
        let record = owner.installation ?? (try? vault.receipt(account.transcript.transcriptHash))?.evidence
        return record?.kind == "rotate" && record?.deviceID == endpoint.keys.id
    }

    private func presentation(_ directory: EncryptionDirectory, endpoint: Endpoint) -> EncryptionAccessState {
        let accountID = endpoint.archive.account.archiveID
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let devices = directory.account.devices.filter { $0.archiveID == accountID && $0.revokedAt == nil }
        return EncryptionAccessState(
            phase: .ready,
            devices: devices.map { device in
                .init(id: device.id, current: device.id == endpoint.keys.id,
                      added: device.createdAt.flatMap { try? format.parse($0) })
            },
            requests: directory.requests.compactMap { request in
                guard request.approverArchiveID == accountID, let expires = try? request.expiration, expires > .now,
                      request.device.id != endpoint.keys.id else { return nil }
                return .init(id: request.id, scope: request.scope, expires: expires)
            },
            cloudRecoveryEnabled: endpoint.cloud,
            earlierContent: directory.account.importPhase.flatMap(EncryptionAccessState.EarlierContent.init),
            ownImportRevision: directory.account.importRevision,
            partnerImportRevision: directory.partner?.importRevision
        )
    }
}

private nonisolated extension EncryptionAccessState {
    mutating func showHistory(
        _ session: EncryptionSession, directory: EncryptionDirectory, pair: VerifiedPair, previous: EncryptionPin?,
        method: AutomaticCheck?
    ) throws {
        checkedPair = try .init(pair, method: method)
        change = .init(since: previous, in: pair)
        if let revision = session.historyRevision {
            historyAccess = .init(
                archive: session.archiveID, revision: revision,
                priorArchives: Set(session.archives.keys).subtracting([session.archiveID]),
                personalHistoryIncomplete: directory.account.accounts.contains { session.archives[$0.archiveID] == nil }
            )
        }
        canAskForEarlierHistory = pair.epochs.contains {
            $0.acceptedBy != nil && session.epochs[$0.id] == nil
        }
    }
}
