import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct RestorePair {
    let server = RestoreDirectory()
    let alice: RestorePhone
    let bob: RestorePhone

    init() async throws {
        let first = UUID()
        let second = UUID()
        alice = RestorePhone(user: first, peer: second, server: server)
        bob = RestorePhone(user: second, peer: first, server: server)
        _ = try await alice.resolve(.create)
        _ = try await bob.resolve(.create)
    }

    func confirm() async throws -> (alice: EncryptionSession, bob: EncryptionSession) {
        guard case .verify(let first) = try await alice.resolve().state.phase,
              case .verify(let second) = try await bob.resolve().state.phase,
              case .awaitingConfirmation = try await alice.resolve(.verify(code: second)).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await bob.resolve(.verify(code: first))
        return try await (alice.ready(), bob.ready())
    }
}

nonisolated enum RestoreError: Error { case unexpected }

nonisolated struct RestorePhone: EncryptionRemote {
    let user: UUID
    let peer: UUID
    let server: RestoreDirectory
    let storage = LifecycleStore()
    var losesProposalReply = false
    var losesReplacementReply = false
    var losesAcceptanceReply = false

    func resolve(_ action: EncryptionAction = .refresh) async throws -> EncryptionResolution {
        // Every call starts a fresh coordinator. Only this phone's vault persists.
        let vault = EncryptionVault(user: user, storage: storage)
        return try await EncryptionCoordinator(vault: vault, remote: self, endOtherSignIns: {}).resolve(action)
    }

    /// Copies what iCloud Keychain synchronizes to `phone`.
    func deliverKeychain(to phone: RestorePhone) throws {
        for name in try storage.names(synchronized: true) {
            let data = try #require(try storage.read(name, synchronized: true))
            try phone.storage.insert(data, name: name, synchronized: true)
        }
    }

    /// Another installation of the same person, with what iCloud Keychain synchronized.
    func copiedCloud() throws -> RestorePhone {
        let copy = RestorePhone(user: user, peer: peer, server: server)
        try deliverKeychain(to: copy)
        return copy
    }

    func ready() async throws -> EncryptionSession {
        let result = try await resolve()
        try #require(result.state.phase == .ready)
        let session = try #require(result.session)
        try #require(session.identity.partnerID == peer)
        try #require(session.identity.epochID != nil)
        return session
    }

    func directory() async -> EncryptionDirectory { await server.state.directory(for: self) }
    func create(_ creation: VaultCreation) async { await server.create(creation) }
    func replace(_ change: VaultReplacement) async throws {
        try await server.replace(change)
        if losesReplacementReply { throw URLError(.networkConnectionLost) }
    }
    func propose(_ epoch: RelationshipEpoch) async throws {
        await server.propose(epoch)
        if losesProposalReply { throw URLError(.networkConnectionLost) }
    }

    func accept(_ acceptance: EpochAcceptance) async throws {
        try await server.accept(acceptance)
        if losesAcceptanceReply { throw URLError(.networkConnectionLost) }
    }
    func restore(_ receipt: EpochRestoration) async throws { try await server.restore(receipt, from: self) }
    func restoreArchives(_ repair: VaultRestoration) async throws { try await server.restoreArchives(repair) }
    func resume(_ presence: InstallationPresence) async throws { try await server.mark(presence, for: user) }

    func request(_ proposal: DeviceProposal) throws -> EncryptionRequest { throw RestoreError.unexpected }
    func fetchRequest(_ id: UUID) throws -> EncryptionRequest { throw RestoreError.unexpected }
    func releasedPage(_ id: UUID, cursor: String?) throws -> ReleasedPage { throw RestoreError.unexpected }
    func storePage(_ upload: HistoryUpload) throws { throw RestoreError.unexpected }
    func historyPage(_ id: UUID, page: Int) throws -> Data { throw RestoreError.unexpected }
    func acceptHistory(_ id: UUID, receipt: String) throws { throw RestoreError.unexpected }
    func decline(_ id: UUID) throws { throw RestoreError.unexpected }
    func approve(_ approval: DeviceApproval) throws { throw RestoreError.unexpected }
    func enroll(_ enrollment: DeviceEnrollment) throws { throw RestoreError.unexpected }
}

nonisolated struct RestoreSnapshot: Sendable {
    var people: [UUID: EncryptionPerson] = [:]
    var couple: UUID? = UUID()
    var epochs: [RelationshipEpoch] = []
    var privateInvite: PrivateInvitationRoute?

    func directory(for phone: RestorePhone) -> EncryptionDirectory {
        let owner = people[phone.user] ?? EncryptionPerson(userID: phone.user, accounts: [], devices: [])
        let other = people[phone.peer] ?? EncryptionPerson(userID: phone.peer, accounts: [], devices: [])
        let partner = EncryptionPerson(userID: phone.peer, accounts: other.accounts.map { current in
            var publicAccount = current
            publicAccount.signature = nil
            publicAccount.backup = nil
            return publicAccount
        }, devices: other.devices)
        return EncryptionDirectory(
            account: owner, partner: couple == nil ? nil : partner, coupleID: couple,
            epochs: couple == nil ? [] : epochs, requests: [], privateInvite: currentInvitation
        )
    }

    private var currentInvitation: PrivateInvitationRoute? {
        // The live directory drops the route as soon as a manual proposal
        // replaces an incomplete or failed typed check.
        guard let typed = privateInvite?.typed, let first = epochs.first else { return privateInvite }
        guard first.creatorID == privateInvite?.joinerID, typed.failed != true,
              typed.confirmation != nil, first.senderDeviceID == typed.joinerDeviceID else { return nil }
        return privateInvite
    }
}

actor RestoreDirectory {
    enum Attempt: Equatable, Sendable { case create, replace, propose, accept, restore, restoreArchives }
    private(set) var attempts: [Attempt] = []
    private(set) var state = RestoreSnapshot()
    var typedOutbox: [TypedInvitation.Message] = []
    var refusesTypedMessages = false
    private(set) var rotation: VaultReplacement?
    private(set) var receipt: EpochRestoration?

    func rewind(_ snapshot: RestoreSnapshot) {
        state = snapshot
        attempts = []
        rotation = nil
        receipt = nil
    }

    /// Checked the way `encryption.ts` checks `sign_out_device` and `resume_device`.
    func mark(_ presence: InstallationPresence, for user: UUID) throws {
        var owner = try #require(state.people[user])
        let device = try owner.device(presence.deviceID)
        try #require(device.revokedAt == nil && device.archiveID == presence.archiveID)
        let kind = presence.change == .signedOut ? "signout1" : "resume1"
        try [kind, user.encryptionID, presence.archiveID.encryptionID, presence.deviceID.encryptionID]
            .joined(separator: ".")
            .verify(signature: presence.proof, key: P256.Signing.PublicKey(x963Representation: device.signingKey))
        let others = (owner.signedOut ?? []).filter { $0 != presence.deviceID }
        let hidden = presence.change == .signedOut ? others + [presence.deviceID] : others
        owner.signedOut = hidden.isEmpty ? nil : hidden
        state.people[user] = owner
    }

    func create(_ command: VaultCreation) {
        attempts.append(.create)
        let owner = command.account.userID
        var device = command.device
        device.createdAt = "2026-12-13T01:00:00.000Z"
        state.people[owner] = EncryptionPerson(
            userID: owner, accounts: [command.account], devices: [device],
            installation: VaultInstallation(kind: "create", deviceID: command.device.id, proof: command.proof)
        )
    }

    func replace(_ change: VaultReplacement) throws {
        attempts.append(.replace)
        let owner = change.account.userID
        let profile = try #require(state.people[owner])
        let previous = try #require(try profile.current())
        try #require(change.account.predecessor == previous.transcript.transcriptHash)
        var accounts = profile.accounts
        var devices = profile.devices
        let stamp = "2026-12-14T01:00:00.000Z"
        for index in accounts.indices where accounts[index].archiveID == previous.archiveID {
            accounts[index].supersededAt = stamp
            accounts[index].backup = nil
            accounts[index].signature = nil
        }
        for index in devices.indices where devices[index].archiveID == previous.archiveID {
            devices[index].revokedAt = stamp
        }
        if let index = state.epochs.indices.last { state.epochs[index].endedAt = stamp }
        var replacement = change.device
        replacement.createdAt = stamp
        let installation = VaultInstallation(
            kind: change.authorization.kind, deviceID: change.device.id, proof: change.proof,
            previousDeviceID: change.authorization.deviceID.flatMap(UUID.init(uuidString:)),
            previousSignature: change.authorization.signature, requestHash: change.authorization.requestHash
        )
        state.people[owner] = EncryptionPerson(
            userID: owner, accounts: accounts + [change.account], devices: devices + [replacement],
            installation: installation
        )
        rotation = change
    }

    func restoreArchives(_ repair: VaultRestoration) throws {
        let final = try #require(repair.records.last)
        try VaultRestoration.message(repair.records).verify(signature: repair.proof, key: final.account.signing)
        let prior = attempts
        for record in repair.records {
            let evidence = record.evidence
            if let device = record.previousDevice {
                let user = record.account.userID
                let owner = try #require(state.people[user])
                try #require(evidence.kind == "rotate" && evidence.previousDeviceID == device.id)
                try #require(!owner.devices.contains { $0.id == device.id })
                let issuer = try #require(try owner.current())
                _ = try device.verified(under: issuer)
                state.people[user] = EncryptionPerson(
                    userID: user, accounts: owner.accounts, devices: owner.devices + [device]
                )
            }
            if evidence.kind == "create" {
                create(VaultCreation(account: record.account, device: record.device, proof: evidence.proof))
            } else {
                try replace(VaultReplacement(
                    account: record.account, device: record.device, proof: evidence.proof,
                    authorization: .init(kind: evidence.kind, deviceID: evidence.previousDeviceID?.encryptionID,
                                         signature: evidence.previousSignature, requestHash: evidence.requestHash)
                ))
            }
        }
        attempts = prior + [.restoreArchives]
    }

    func propose(_ epoch: RelationshipEpoch) {
        attempts.append(.propose)
        state.epochs.append(epoch)
    }

    func accept(_ confirmation: EpochAcceptance) throws {
        attempts.append(.accept)
        let index = try #require(state.epochs.firstIndex { $0.id == confirmation.id })
        state.epochs[index].acceptedBy = confirmation.deviceID
        state.epochs[index].acceptance = confirmation.signature
    }

    func restore(_ command: EpochRestoration, from phone: RestorePhone) throws {
        attempts.append(.restore)
        for receipt in command.history ?? [] {
            var historical = receipt.record
            let previous = try state.directory(for: phone).activePair()
            try #require(previous.active == nil && historical.coupleID == previous.coupleID)
            try #require(historical.generation == previous.next && historical.predecessor == previous.predecessor)
            historical.endedAt = "2026-12-14T02:00:00.000Z"
            state.epochs.append(historical)
        }
        let directory = state.directory(for: phone)
        let pair = try directory.activePair()
        var epoch = command.epoch
        try #require(epoch.coupleID == pair.coupleID)
        try #require(epoch.acceptedBy == nil && epoch.acceptance == nil && epoch.endedAt == nil)
        if let pending = pair.active {
            try #require(pending.acceptedBy == nil && pending.transcript == epoch.transcript)
            try #require(pending.signature == epoch.signature)
        } else {
            try #require(epoch.generation == pair.next && epoch.predecessor == pair.predecessor)
        }
        let partner = try #require(directory.partner)
        let own = directory.account
        epoch.acceptedBy = command.acceptedBy
        epoch.acceptance = command.acceptance
        let creator = epoch.creatorID == phone.user ? own : partner
        let recipient = epoch.creatorID == phone.user ? partner : own
        try epoch.verify(creator: creator, recipient: recipient, historical: false)
        if pair.active != nil { state.epochs.removeLast() }
        state.epochs.append(epoch)
        receipt = command
    }
}
