import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct TypedInvitationTests {
    @Test func aMissingInvitingDeviceStillAllowsOneManualCheckWithoutCompletingTheExchange() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try scenario.inviter.store.sweep(all: true)
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        let waiting = try await phones.bob.resolve()
        #expect(waiting.state.automaticCheck == .invitation)
        #expect(waiting.state.canCheckInstead)
        #expect(waiting.state.waitingForTypedReply)
        let receiver = try #require(waiting.state.comparison)
        let sender = try #require(try await phones.alice.resolve().state.comparison)
        #expect(sender.safetyCode == receiver.safetyCode)
        var qr = PartnerCheckJourney()
        qr.show(receiver)
        let payload = try #require(qr.displayedQR)
        let scan = try #require(sender.scan(payload))
        _ = try await phones.alice.resolve(.confirmPartner(scan))
        let second = try await phones.bob.resolve()
        #expect(second.state.automaticCheck == nil)
        #expect(!second.state.canCheckInstead)
        #expect(second.state.needsOnlyTheirCode)
        #expect(second.session?.identity.epochID == nil)
        let confirmedScan = try #require(second.state.comparison)
        qr.updated(from: receiver, to: confirmedScan)
        #expect(qr.page == .witnessed)
        let witness = try #require(qr.confirmation)
        let bob = try await phones.bob.resolve(.confirmPartner(witness))
        let alice = try await phones.alice.resolve()
        let epoch = try #require(bob.session?.identity.epochID)
        #expect(alice.session?.identity.epochID == epoch)
        #expect(await phones.server.attempts == [.propose, .accept])
    }

    @Test func signedPacketsResumeAfterRelaunchAndOnlyTheConfirmedPairOpensContent() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let waiting = try await phones.alice.resolve()
        #expect(waiting.state.automaticCheck == .invitation)
        #expect(waiting.state.waitingForInviteProposal)
        #expect(waiting.session?.identity.epochID == nil)
        let steps: [TypedInvitation.Message.Step] = [.offer, .reply, .confirmation]
        for step in steps {
            let sender = step == .reply ? phones.alice : phones.bob
            let packet = try await scenario.send(step, from: sender)
            let repeated = try await scenario.send(step, from: sender)
            #expect(packet == repeated)
            #expect(await phones.server.state.epochs.isEmpty)
            try await scenario.deliver(repeated)
        }
        let first = try await phones.alice.resolve()
        #expect(first.session?.identity.epochID == nil)
        let proposal = try await phones.bob.resolve()
        #expect(proposal.state.automaticCheck == .invitation)
        #expect(!proposal.state.canCheckInstead)
        #expect(proposal.session?.identity.epochID == nil)
        let accepted = try await phones.alice.resolve()
        let confirmed = try await phones.bob.resolve()
        #expect(accepted.state.checkedPair?.method == .invitation)
        #expect(confirmed.state.checkedPair?.method == .invitation)
        let alice = try #require(accepted.session)
        let bob = try #require(confirmed.session)
        let id = try #require(alice.identity.epochID)
        #expect(try alice.relationshipKey(for: id) == bob.relationshipKey(for: id))
        #expect(await phones.server.attempts == [.propose, .accept])
        for phone in [phones.alice, phones.bob] {
            let local = try phone.storage.names(synchronized: false)
            let cloud = try phone.storage.names(synchronized: true)
            #expect(!local.contains(where: TypedInvitationStore.isBearer))
            #expect(!cloud.contains(where: EncryptionInvitationStore.isCredential))
            #expect(try EncryptionInvitationStore(phone.storage).claim(scenario.preview.id)?.id == id)
        }
    }

    @Test func aTypoEndsBothWaitsAndCannotBeCorrectedBehindTheUsersBack() async throws {
        let scenario = try await TypedInvitationFixture(mistyped: true)
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        let refusal = try await scenario.send(.fail, from: phones.bob)
        #expect(refusal.packet == "-")
        try await scenario.deliver(refusal)
        try await scenario.expectManual(phones.alice)
        try await scenario.expectManual(phones.bob)
        #expect(throws: (any Error).self) {
            try scenario.joiner.stage(scenario.code, binding: scenario.recipient)
        }
        let opened = try await phones.confirm()
        #expect(opened.alice.identity.epochID == opened.bob.identity.epochID)
        for phone in [phones.alice, phones.bob] {
            #expect(await phone.directory().privateInvite == nil)
            #expect(try !phone.storage.names(synchronized: false).contains(where: TypedInvitationStore.isBearer))
        }
    }

    @Test(arguments: [false, true])
    func reportingAMismatchOutlivesRelaunchAndLateValidResponses(onInviter: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let reader = onInviter ? phones.alice : phones.bob
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        let late = try await scenario.send(.reply, from: phones.alice)
        if onInviter { try await scenario.deliver(late) }
        let waiting = try await reader.resolve()
        #expect(waiting.state.canCheckInstead)
        let scope = try #require(waiting.state.verificationScope)
        let vault = EncryptionVault(user: reader.user, storage: reader.storage)
        try EncryptionCoordinator(vault: vault, remote: reader).requireManualCheck(scope)
        #expect(try vault.item(scope.manualCheckKey, sync: true) == nil)
        if onInviter {
            try await scenario.deliver(scenario.send(.confirmation, from: phones.bob))
            _ = try await phones.bob.resolve()
        } else {
            try await scenario.deliver(late)
        }
        for _ in 0..<2 {
            let stopped = try await reader.resolve()
            guard case .verify = stopped.state.phase else {
                Issue.record("A delayed message replaced a reported mismatch")
                return
            }
            #expect(stopped.session?.identity.epochID == nil)
            #expect(stopped.state.automaticCheck == nil)
        }
        #expect(await phones.server.state.epochs.first?.acceptedBy == nil)
        #expect(await phones.server.typedOutbox.isEmpty)
    }

    @Test(arguments: [0, 1, 2])
    func aDifferentPeerPacketIsRefusedEvenAfterRestoringTheRelay(index: Int) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let steps: [TypedInvitation.Message.Step] = [.offer, .reply, .confirmation]
        for step in steps.prefix(index + 1) {
            try await scenario.deliver(scenario.send(step, from: step == .reply ? phones.alice : phones.bob))
        }
        let reader = index == 1 ? phones.bob : phones.alice
        let original = await phones.server.state
        if index < 2 {
            _ = try await scenario.send(steps[index + 1], from: reader)
        } else {
            let waiting = try await reader.resolve()
            #expect(waiting.state.automaticCheck == .invitation)
        }
        var altered = original
        switch index {
        case 0: altered.privateInvite?.typed?.offer?[19] ^= 1
        case 1: altered.privateInvite?.typed?.reply?[50] ^= 1
        default: altered.privateInvite?.typed?.confirmation?[11] ^= 1
        }
        await phones.server.rewind(altered)
        try await scenario.expectManual(reader)
        #expect(await phones.server.state.epochs.isEmpty)
    }

    @Test(arguments: [false, true])
    func aLostPeerRecordCannotBeRecreatedAfterSendingTheResult(onInviter: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        var report: TypedInvitation.Message?
        if onInviter {
            try await scenario.deliver(scenario.send(.confirmation, from: phones.bob))
            var altered = await phones.server.state
            altered.privateInvite?.typed?.confirmation?[0] ^= 1
            await phones.server.rewind(altered)
            report = try await scenario.send(.fail, from: phones.alice)
            altered.privateInvite?.typed?.confirmation?[0] ^= 1
            await phones.server.rewind(altered)
        } else {
            _ = try await scenario.send(.confirmation, from: phones.bob)
        }
        let reader = onInviter ? phones.alice : phones.bob
        let label = onInviter ? "finish" : "peer"
        let previous = try reader.storage.names(synchronized: false)
        let commitment = try #require(previous.first { $0.hasPrefix("typed-attempt1." + label + ".") })
        try reader.storage.removePrivateInvitationItem(named: commitment)
        try await scenario.expectManual(reader, resending: report)
        #expect(try reader.storage.read(commitment, synchronized: false) == nil)
    }

    @Test(arguments: [false, true])
    func aDamagedFirstConfirmationConsumesTheAttempt(onInviter: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        if onInviter {
            try await scenario.deliver(scenario.send(.confirmation, from: phones.bob))
        }
        let receiver = onInviter ? phones.alice : phones.bob
        let clean = await phones.server.state
        var damaged = clean
        if onInviter {
            damaged.privateInvite?.typed?.confirmation?[0] ^= 1
        } else {
            damaged.privateInvite?.typed?.reply?[95] ^= 1
        }
        await phones.server.rewind(damaged)
        let report = try await scenario.send(.fail, from: receiver)
        await phones.server.rewind(clean)
        try await scenario.expectManual(receiver, resending: report)
    }

    @Test(arguments: [0, 1, 2, 3])
    func aSwappedPublicRouteDoesNotGetAnotherOffer(index: Int) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        _ = try await scenario.send(.offer, from: phones.bob)
        var altered = await phones.server.state
        let current = try #require(altered.privateInvite)
        let slot = try #require(current.typed)
        if index == 0 { altered.couple = UUID() }
        altered.privateInvite = .init(
            id: index == 3 ? UUID() : current.id, inviterID: current.inviterID, joinerID: current.joinerID,
            expiresAt: current.expiresAt,
            typed: .init(id: index == 1 ? UUID() : slot.id, inviterDeviceID: index == 2 ? UUID() : slot.inviterDeviceID)
        )
        await phones.server.rewind(altered)
        try await scenario.expectManual(phones.bob)
    }

}

// MARK: - Sign-out and account changes

extension TypedInvitationTests {
    @Test func purgeRemovesInputAndSessionSecretsWithoutEnablingAnotherGuess() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let inbox = scenario.joiner
        let reference = try inbox.capture(scenario.code)
        #expect(try inbox.incoming(reference).display == scenario.code.display)
        #expect(!String(reflecting: scenario.code).contains(scenario.code.display))
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        for phone in [phones.alice, phones.bob] {
            let store = EncryptionInvitationStore(phone.storage)
            try store.sweep(all: true)
            let keys = try phone.storage.names(synchronized: false)
            #expect(!keys.contains(where: TypedInvitationStore.isBearer))
            #expect(keys.contains(where: TypedInvitationStore.isRecord))
            #expect(!keys.contains(where: { $0.contains(scenario.code.locator) }))
            try await scenario.expectManual(phone)
        }
        #expect(throws: (any Error).self) { try inbox.incoming(reference) }
        #expect(throws: (any Error).self) { try inbox.stage(scenario.code, binding: scenario.recipient) }
    }

    @Test func changingAccountsOnOneInstallationCannotRestartAPublicLocator() throws {
        let shared = LifecycleStore()
        let original = LifecycleStore(installation: shared)
        let replacement = LifecycleStore(installation: shared)
        let alice = TypedInvitationStore(store: .init(original))
        let bob = TypedInvitationStore(store: .init(replacement))
        let code = try TypedInvitation.Code.issue(for: "9MA7P8")
        let first = try Self.binding(for: code)
        try alice.stage(code, binding: first)
        let pending = try #require(try alice.read(first.invite))
        // Both accounts could have staged this locator before either signed a message.
        let second = try Self.binding(for: code)
        try bob.stage(code, binding: second)
        let staged = try #require(try bob.read(second.invite))
        let context = Data(repeating: 1, count: 32)
        try alice.bind(pending, context: context)
        try alice.bind(pending, context: context)
        try alice.store.sweep(all: true)
        try EncryptionInvitationStore(shared).sweep(all: true)
        #expect(try shared.names(synchronized: true).isEmpty)
        #expect(try !shared.names(synchronized: false).contains(where: TypedInvitationStore.isBearer))
        #expect(throws: ContentProtectionError.conflictingRevision) { try bob.bind(staged, context: context) }
        let changed = try Self.binding(for: code)
        #expect(throws: ContentProtectionError.staleRevision) { try bob.stage(code, binding: changed) }
    }

    private static func binding(for code: TypedInvitation.Code) throws -> TypedInvitation.Binding {
        let invite = EncryptionInvitationStore.Preview(
            id: UUID(), code: code.locator, expiresAt: .now.addingTimeInterval(600), inviterID: UUID()
        )
        return try .init(
            invite, slot: UUID(), device: UUID(), ownerHash: UUID().encryptionID.transcriptHash, role: .joiner
        )
    }
}
