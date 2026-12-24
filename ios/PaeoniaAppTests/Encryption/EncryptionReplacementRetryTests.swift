import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Partner recovery on the same installation, including across app launches.
struct EncryptionReplacementRetryTests {
    @Test func anExpiredRequestMustBeCheckedBeforeRequestingAnotherCode() async throws {
        let recovery = try await PartnerRecovery()
        // A server-expired request can still be the request the phone remembers.
        await recovery.board.consume(recovery.request)
        await #expect(throws: ContentProtectionError.unverified) {
            try await recovery.phone.resolve(.request(.released))
        }
        let checked = try await recovery.phone.resolve(.refresh)
        #expect(checked.state.phase == .recovery(partnerAvailable: true))
        let next = try await recovery.phone.resolve(.request(.released))
        guard case .request(let code, let expires, .released) = next.state.phase else {
            Issue.record("Expected a fresh partner request")
            return
        }
        #expect(code != recovery.code)
        #expect(expires > .now)
        #expect(await recovery.board.replacements.isEmpty)
    }

    @Test func repairingAnApprovedReplacementNeedsNoFreshGrantAndNeverUnlocksPersonalHistory() async throws {
        let recovery = try await PartnerRecovery()
        let base = await recovery.pair.server.state
        try await recovery.approve()
        _ = try await recovery.phone.resolve()
        let latest = try await recovery.confirm()
        let original = recovery.before.bob.session
        await recovery.pair.server.rewind(base)
        let next = recovery.fresh.coordinator()
        guard case .repair(let offer) = try await next.resolve().state.phase else {
            Issue.record("Expected a replacement repair")
            return
        }
        #expect(await recovery.pair.server.attempts.isEmpty)
        let session = try #require(try await next.resolve(.repair(offer)).session)
        #expect(session.identity == latest.bob.identity)
        #expect(session.archives[original.archiveID] == nil)
        #expect(session.released == latest.bob.released)
        #expect(await recovery.board.approvals == 1)
        #expect(await recovery.pair.server.attempts == [.restoreArchives, .restore])
        #expect(try await recovery.alice.resolve().session?.identity == latest.alice.identity)
    }

    @Test(arguments: [false, true])
    func aReplacementLostBeforeCommitRetriesTheSameSignedChangeWithoutAnotherApproval(relaunch: Bool) async throws {
        var recovery = try await PartnerRecovery()
        try await recovery.loseApprovedReplacement(relaunch: relaunch)
        let before = await recovery.board.replacements
        try #require(before.count == 1)
        try #require(before[0].authorization.kind == "released")
        try #require(before[0].authorization.requestID == recovery.request.encryptionID)
        try #require(try await recovery.current().transcript == recovery.before.bob.account.transcript)

        let retry = try await recovery.phone.resolve()
        guard case .verify = retry.state.phase else {
            Issue.record("a retried replacement needs a fresh pair check, got \(retry.state.phase)")
            return
        }
        let sent = await recovery.board.replacements
        try #require(sent.count == 2)
        #expect(sent[1].authorization.kind == sent[0].authorization.kind)
        #expect(sent[1].authorization.requestID == sent[0].authorization.requestID)
        #expect(sent[1].proof == sent[0].proof)
        #expect(sent[1].account.backup == sent[0].account.backup)
        #expect(sent[1].account.signature == sent[0].account.signature)
        #expect(sent[1].device.certificate == sent[0].device.certificate)
        #expect(sent[1].device.transcript == sent[0].device.transcript)
        #expect(await recovery.board.approvals == 1)
        #expect(await recovery.board.requests.count == 1)
        #expect(await recovery.board.requests[recovery.request]?.consumedAt != nil)
        let head = try await recovery.current()
        #expect(head.backup == sent[0].account.backup)
        #expect(head.predecessor == recovery.before.bob.account.transcript.transcriptHash)

        let after = try await recovery.confirm()
        let old = recovery.before.bob.session
        let epoch = try #require(old.identity.epochID)
        #expect(after.bob.identity.deviceID == sent[0].device.id)
        #expect(after.bob.archiveID == sent[0].account.archiveID)
        #expect(after.bob.archives[old.archiveID] == nil)
        #expect(!after.bob.archives.values.contains(old.archiveKey))
        #expect(after.bob.identity.epochID != epoch)
        #expect(after.bob.identity.epochID == after.alice.identity.epochID)
        #expect(try after.bob.sharedKey(for: epoch) == recovery.before.alice.sharedKey(for: epoch))
    }

    /// The directory cannot swap in different released history behind a staged replacement.
    @Test(arguments: [false, true])
    func aDifferentApprovalAfterALostReplacementIsRefused(relaunch: Bool) async throws {
        var recovery = try await PartnerRecovery()
        try await recovery.loseApprovedReplacement(relaunch: relaunch)

        let alice = PaeoniaEncryption()
        alice.install(recovery.before.alice)
        let letter = try alice.sealEphemeral(Data("opened letter".utf8), for: ContentBinding(
            "letter_body", object: UUID().encryptionID, revision: UUID().encryptionID, audience: .gated
        ))
        await recovery.board.reopen(recovery.request, serving: [letter])
        try await recovery.approve()
        try #require(await recovery.board.approvals == 2)
        try #require(await recovery.board.requests[recovery.request]?.historyID != nil)

        await #expect(throws: (any Error).self) { try await recovery.phone.resolve() }
        #expect(await recovery.board.replacements.count == 1)
        #expect(try await recovery.current().transcript == recovery.before.bob.account.transcript)
    }

    @Test func aDeclinedReplacementCannotResumeAfterRelaunch() async throws {
        var recovery = try await PartnerRecovery()
        try await recovery.loseApprovedReplacement(relaunch: true)
        _ = try await recovery.alice.resolve(.decline(request: recovery.request))

        let result = try await recovery.phone.resolve()
        #expect(result.state.phase == .recovery(partnerAvailable: true))
        #expect(result.session == nil)
        #expect(await recovery.board.replacements.count == 1)
        #expect(try await recovery.current().transcript == recovery.before.bob.account.transcript)
    }

    @Test(arguments: [true, false])
    func aMatchingICloudKeyThatArrivesWhileWaitingUnlocksTheExistingAccount(approved: Bool) async throws {
        let recovery = try await PartnerRecovery()
        if approved { try await recovery.approve() }
        try recovery.deliverICloudKeychain()

        let unlocked = try await recovery.phone.resolve()
        #expect(unlocked.state.phase == .ready)
        let session = try #require(unlocked.session)
        let old = recovery.before.bob.session
        #expect(session.archiveID == old.archiveID)
        #expect(session.archiveKey == old.archiveKey)
        #expect(session.identity.epochID == old.identity.epochID)
        #expect(session.identity.deviceID != old.identity.deviceID)
        #expect(await recovery.board.replacements.isEmpty)
        #expect(try await recovery.current().transcript == recovery.before.bob.account.transcript)

        #expect(try await recovery.phone.resolve().state.phase == .ready)
        #expect(await recovery.board.replacements.isEmpty)
    }
}

/// Bob loses his phone. A fresh install asks Alice for released history.
private struct PartnerRecovery {
    struct Before {
        let alice: EncryptionSession
        let bob: (session: EncryptionSession, account: EncryptionAccount)
    }

    let pair: RestorePair
    let board: ApprovalBoard
    let alice: ApprovingPhone
    let fresh: ApprovingPhone
    private(set) var phone: EncryptionCoordinator
    let before: Before
    let code: String
    let request: UUID

    init() async throws {
        pair = try await RestorePair()
        let sessions = try await pair.confirm()
        let account = try #require(try await pair.server.state.people[pair.bob.user]?.current())
        before = Before(alice: sessions.alice, bob: (sessions.bob, account))
        board = ApprovalBoard(server: pair.server)
        alice = ApprovingPhone(phone: pair.alice, board: board)
        fresh = ApprovingPhone(
            phone: RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server), board: board
        )
        phone = fresh.coordinator()
        try #require(try await phone.resolve().state.phase == .recovery(partnerAvailable: true))
        guard case .request(let shown, _, .released) = try await phone.resolve(.request(.released)).state.phase else {
            throw RestoreError.unexpected
        }
        code = shown
        let waiting = try await alice.resolve().state.requests
        try #require(waiting.count == 1 && waiting.first?.scope == .released)
        request = try #require(waiting.first).id
    }

    func approve() async throws {
        _ = try await alice.resolve(.approve(request: request, code: code))
    }

    mutating func loseApprovedReplacement(relaunch: Bool) async throws {
        try await approve()
        await board.loseNextReplacement()
        await #expect(throws: ApprovalBoard.Lost.self) { try await phone.resolve() }
        if relaunch { phone = fresh.coordinator() }
    }

    func current() async throws -> EncryptionAccount {
        let state = await pair.server.state
        return try #require(try state.people[pair.bob.user]?.current())
    }

    /// Delayed iCloud Keychain sync: everything the lost phone synchronized appears here.
    func deliverICloudKeychain() throws {
        let source = pair.bob.storage
        for name in try source.names(synchronized: true) {
            let value = try #require(try source.read(name, synchronized: true))
            try fresh.phone.storage.insert(value, name: name, synchronized: true)
        }
    }

    func confirm() async throws -> (alice: EncryptionSession, bob: EncryptionSession) {
        guard case .verify(let first) = try await alice.resolve().state.phase,
              case .verify(let second) = try await phone.resolve().state.phase,
              case .awaitingConfirmation = try await alice.resolve(.verify(code: second)).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await phone.resolve(.verify(code: first))
        let bob = try await phone.resolve()
        let ready = try await alice.resolve()
        try #require(ready.state.phase == .ready && bob.state.phase == .ready)
        return try (#require(ready.session), #require(bob.session))
    }
}
