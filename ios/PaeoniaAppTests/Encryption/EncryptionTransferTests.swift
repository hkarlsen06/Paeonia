import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionTransferTests {
    @Test func approvalFitsAfterManyKeyChangesAndKeepsTheLatestSeparation() throws {
        let transfer = try Transfer(.personal)
        let owner = EncryptionPin(owner: transfer.owner)
        let ended = try transfer.pin(for: UUID(), number: 4)
        let couple = UUID()
        let generations = try (1...100).map { try transfer.pin(for: couple, number: $0) }
        let latest = try #require(generations.last)
        let older = generations.dropLast().flatMap { [$0, $0.retired()] }
        let pins = [owner, ended.retired(), latest] + older + [ended]
        let approved = try transfer.approve(code: transfer.code.display, pins: pins)
        let packet = try #require(approved.approval)
        #expect(packet.count <= 65_536)
        let restored = try JSONDecoder().decode(PersonalTransfer.self, from: transfer.open(approved))
        #expect(restored.pins.count == 3)
        #expect(restored.pins.contains(owner))
        #expect(try EncryptionPin.highest(restored.pins, for: couple) == latest)
        #expect(try EncryptionPin.highest(restored.pins, for: #require(ended.couple)) == ended.retired())

        let conflict = try transfer.pin(for: couple, number: latest.epochNumber)
        #expect(throws: ContentProtectionError.revoked) {
            try transfer.approve(code: transfer.code.display, pins: pins + [conflict])
        }
    }

    @Test(arguments: [RecoveryScope.personal, .released, .history])
    func anotherScopeCannotCarryTheApproval(_ scope: RecoveryScope) throws {
        let transfer = try Transfer(scope)
        let contents: EncryptionRequest.Contents = scope == .personal
            ? .partner(nil)
            : .personal(secret: transfer.secret, pins: [EncryptionPin(owner: transfer.account)])
        #expect(throws: ContentProtectionError.wrongContext) {
            try transfer.request.authorize(
                code: transfer.code.display, on: transfer.old, session: transfer.session,
                approver: transfer.account, contents: contents
            )
        }
    }

    @Test(arguments: [RecoveryScope.personal, .released, .history])
    func bothPhonesNeedTheSamePrivateCode(_ scope: RecoveryScope) throws {
        let transfer = try Transfer(scope)
        let request = transfer.request
        let input = transfer.code.display.lowercased().replacingOccurrences(of: " ", with: "-")
        #expect(input.filter { $0 != "-" }.count == 32)
        let known = try TransferCode(entered: input)
        try known.validate(request, under: transfer.account)
        #expect(throws: ContentProtectionError.unverified) {
            try TransferCode().validate(request, under: transfer.account)
        }
        let raw = try JSONEncoder().encode(request)
        #expect(!raw.contains(Data(transfer.code.display.utf8)))
        #expect(throws: ContentProtectionError.unverified) { try transfer.approve(code: TransferCode().display) }
        let accepted = try transfer.approve(code: input)
        let data = try transfer.open(accepted)
        try verifyPayload(data, transfer: transfer, scope: scope)

        // A signed response from the right issuer is insufficient on its own.
        var wrongCode = accepted
        let packet = try TransferCode().wrap(data, for: request, from: transfer.old)
        let proof = try ["approve1", request.transcript, transfer.old.id.encryptionID, packet.base64EncodedString()]
            .joined(separator: ".")
        wrongCode.approval = packet
        wrongCode.signature = try proof.signed(by: transfer.old.signing)
        try proof.verify(signature: #require(wrongCode.signature), key: transfer.old.signing.publicKey)
        #expect(throws: (any Error).self) { try transfer.open(wrongCode) }
        var used = accepted
        used.consumedAt = request.expiresAt
        #expect(throws: ContentProtectionError.expired) { try transfer.open(used) }
        let expiry = try request.expiration
        #expect(throws: ContentProtectionError.expired) { try accepted.check(now: expiry) }
        #expect(throws: ContentProtectionError.expired) { try accepted.check(now: expiry.addingTimeInterval(-661)) }
        #expect(throws: ContentProtectionError.wrongContext) {
            try request.validateProposal(InstallationKeys(), owner: transfer.owner, expectedScope: scope)
        }
    }

    private func verifyPayload(_ data: Data, transfer: Transfer, scope: RecoveryScope) throws {
        switch scope {
        case .personal:
            let payload = try JSONDecoder().decode(PersonalTransfer.self, from: data)
            #expect(payload.secret == transfer.secret.encryptionBytes)
            #expect(payload.pins == [EncryptionPin(owner: transfer.account)])
        case .released, .history:
            let payload = try JSONDecoder().decode(ReleasedHistory.self, from: data)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(PersonalTransfer.self, from: data) }
            #expect(
                payload.epochs[transfer.epoch] == (try transfer.session.sharedKey(for: transfer.epoch)).encryptionBytes
            )
            #expect(payload.epochs[transfer.epoch] != transfer.epochKey.encryptionBytes)
            #expect(payload.grant == nil)
        }
    }

    @Test func aShortOrNonHexCodeIsNeverAccepted() throws {
        let code = TransferCode().display
        for invalid in ["", String(code.dropLast()), code + "0", String(code.dropLast()) + "g"] {
            #expect(throws: ContentProtectionError.unverified) { try TransferCode(entered: invalid) }
        }
    }

    @Test func emptyPagesContinueAndTheGrantAuthenticatesEveryPageInOrder() async throws {
        let transfer = try Transfer(.released)
        let session = transfer.session
        let remote = LifecycleDirectory(user: session.identity.userID)
        let service = PaeoniaEncryption()
        service.install(session)
        let marker = Data("synthetic release fixture".utf8)
        let values = try (0..<193).map { _ in
            try service.sealEphemeral(marker, for: ContentBinding(
                "letter_body", object: UUID().encryptionID, revision: UUID().encryptionID, audience: .gated
            ))
        }
        await remote.serve([
            .init(envelopes: [], cursor: "empty"),
            .init(envelopes: Array(values.prefix(191)), cursor: "next"),
            .init(envelopes: Array(values.suffix(2)), cursor: nil)
        ])
        let result = try await HistoryGrant.prepare(
            request: transfer.request, session: session, keys: transfer.old, remote: remote
        )
        let grant = try #require(result)
        let pages = await remote.uploads
        try #require(pages.count == 2)
        #expect(grant.pageCount == 2)
        #expect(pages.allSatisfy { !$0.packet.contains(marker) })
        let recovered = try await grant.recover(from: remote)
        #expect(recovered.count == 193)
        for item in values {
            let (digest, key) = try HistoryGrant.entry(item, session: session)
            #expect(recovered[digest]?.encryptionBytes == key)
        }
        for other in [pages[0].packet, pages[1].packet.dropLast(), Data()] {
            await remote.substitute(1, with: other)
            await #expect(throws: (any Error).self) { try await grant.recover(from: remote) }
        }
    }

    @Test func anApprovalCantGrantOtherPurposesOrLoopThroughTheSamePage() async throws {
        let transfer = try Transfer(.released)
        let session = transfer.session
        let service = PaeoniaEncryption()
        service.install(session)
        for binding in [
            ContentBinding("draft", object: "object", revision: "v1", audience: .personal),
            ContentBinding("thread_body", object: "object", revision: "v1"),
            ContentBinding("piccante_tile", object: "object", revision: "v1", audience: .gated)
        ] {
            let value = try service.sealEphemeral(Data([1]), for: binding)
            #expect(throws: ContentProtectionError.wrongContext) { try HistoryGrant.entry(value, session: session) }
        }
        let remote = LifecycleDirectory(user: session.identity.userID)
        await remote.serve(Array(repeating: ReleasedPage(envelopes: [], cursor: "loop"), count: 2))
        await #expect(throws: ContentProtectionError.malformed) {
            try await HistoryGrant.prepare(
                request: transfer.request, session: session, keys: transfer.old, remote: remote
            )
        }
        #expect(await remote.uploads.isEmpty)
    }
}

nonisolated private struct Transfer {
    let old = InstallationKeys()
    let next = InstallationKeys()
    let secret = SymmetricKey(size: .bits256)
    let epochKey = SymmetricKey(size: .bits256)
    let code = TransferCode()
    let epoch = UUID()
    let account: EncryptionAccount
    let owner: EncryptionAccount
    let session: EncryptionSession
    let request: EncryptionRequest
    let issuer: EncryptionPerson

    init(_ scope: RecoveryScope) throws {
        let archive = try PersonalArchive.fresh(userID: UUID())
        account = try archive.backup(using: secret)
        let partner = UUID()
        let couple = UUID()
        let device = try archive.certify(old)
        issuer = EncryptionPerson(userID: account.userID, accounts: [account], devices: [device])
        owner = try scope == .personal ? account : PersonalArchive.fresh(userID: partner).account
        let proposal = try next.proposal(userID: owner.userID, archiveID: scope == .released ? UUID() : owner.archiveID)
        let commitment = code.commitment(
            for: proposal, scope: scope, owner: owner.archiveID, approver: account,
            pair: (scope == .personal ? nil : couple, scope == .personal ? nil : epoch)
        )
        request = EncryptionRequest(
            id: UUID(), userID: owner.userID, archiveID: owner.archiveID, device: proposal,
            commitment: commitment, scope: scope, challenge: UUID(), coupleID: scope == .personal ? nil : couple,
            epochID: scope == .personal ? nil : epoch, approverID: account.userID, approverArchiveID: account.archiveID,
            expiresAt: Date().addingTimeInterval(500).ISO8601Format(.init(includingFractionalSeconds: true))
        )
        session = try EncryptionSession(
            identity: .init(
                userID: account.userID, deviceID: old.id, coupleID: couple, partnerID: partner, epochID: epoch
            ),
            archiveID: account.archiveID, archiveKey: archive.key, signingKey: old.signing,
            archives: [account.archiveID: archive.key], epochs: [epoch: epochKey],
            signers: [old.id: device.verified(under: account)]
        )
    }

    func pin(for couple: UUID, number: Int) throws -> EncryptionPin {
        let peer = try PersonalArchive.fresh(userID: UUID()).account
        let row = RelationshipEpoch(
            id: UUID(), coupleID: couple, creatorID: account.userID, creatorArchiveID: account.archiveID,
            partnerArchiveID: peer.archiveID, senderDeviceID: old.id, generation: number, predecessor: "-"
        )
        let pair = VerifiedPair(coupleID: couple, own: account, peer: peer, epochs: [row])
        return EncryptionPin(owner: account, pair: pair)
    }

    func approve(code entered: String, pins: [EncryptionPin]? = nil) throws -> EncryptionRequest {
        let response = try request.authorize(
            code: entered, on: old, session: session, approver: account,
            contents: request.scope == .personal
                ? .personal(secret: secret, pins: pins ?? [EncryptionPin(owner: account)])
                : .partner(nil)
        )
        var result = request
        result.approval = response.approval
        result.approvedBy = response.deviceID
        result.signature = response.signature
        return result
    }

    func open(_ response: EncryptionRequest) throws -> Data {
        try response.unwrap(with: next, approver: issuer, original: request, code: code)
    }
}
