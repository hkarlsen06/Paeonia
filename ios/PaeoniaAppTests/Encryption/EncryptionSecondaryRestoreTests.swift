import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionSecondaryRestoreTests {
    @Test func rotationOnAnEnrolledPhoneSurvivesARewindBeforeEnrollment() async throws {
        let server = RestoreDirectory()
        await server.rewind(RestoreSnapshot(couple: nil))
        let original = RestorePhone(user: UUID(), peer: UUID(), server: server)
        let first = try #require(try await original.resolve(.create).session)
        let before = await server.state
        let phone = try await enroll(from: original)
        let enrolled = try #require(try await phone.resolve().session)
        try #require(enrolled.identity.deviceID != first.identity.deviceID)
        try #require(enrolled.archiveKey == first.archiveKey)
        let rotated = try #require(try await phone.resolve(.rotate).session)
        try #require(rotated.archiveID != first.archiveID)

        await server.rewind(before)
        let restored = try await repair(phone)
        #expect(restored.identity == rotated.identity)
        #expect(restored.archiveKey == rotated.archiveKey)
        #expect(restored.archives[first.archiveID] == first.archiveKey)
        #expect(restored.signers[enrolled.identity.deviceID]?.retired == true)
        #expect(await server.attempts == [.restoreArchives])
        #expect(try await phone.resolve().session?.identity == rotated.identity)
    }

    @Test(arguments: [true, false])
    func aMissingEpochSignerCanBeVerifiedWithoutReactivatingIt(missingProposer: Bool) async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        let phone = try await enroll(from: pair.bob)
        let proposer = missingProposer ? phone : pair.alice
        let recipient = missingProposer ? pair.alice : phone
        guard case .verify(let first) = try await proposer.resolve().state.phase,
              case .verify(let second) = try await recipient.resolve().state.phase,
              case .awaitingConfirmation = try await proposer.resolve(.verify(code: second)).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await recipient.resolve(.verify(code: first))
        let missing = try await phone.ready().identity.deviceID
        let accepted = try await pair.alice.ready()
        let epoch = try #require(await pair.server.state.epochs.first)
        try #require((missingProposer ? epoch.senderDeviceID : epoch.acceptedBy) == missing)
        let aliceCode = missingProposer ? second : first
        _ = try await pair.bob.resolve(.verify(code: aliceCode))

        await pair.server.rewind(before)
        let restored = try await pair.alice.resolve()
        #expect(restored.state.phase == .ready)
        let session = try #require(restored.session)
        #expect(session.identity == accepted.identity)
        #expect(session.epochs == accepted.epochs)
        #expect(session.signers[missing]?.retired != false)
        let peer = try #require(restored.verifiedDirectory?.partner)
        #expect(!peer.devices.contains { $0.id == missing && $0.revokedAt == nil })
        #expect(try await pair.alice.ready().epochs == accepted.epochs)
        #expect(try await pair.bob.ready().epochs == accepted.epochs)
        #expect(await pair.server.attempts == [.restore])
    }

    private func enroll(from original: RestorePhone) async throws -> RestorePhone {
        let phone = RestorePhone(user: original.user, peer: original.peer, server: original.server)
        for name in try original.storage.names(synchronized: true) {
            let data = try #require(try original.storage.read(name, synchronized: true))
            try phone.storage.insert(data, name: name, synchronized: true)
        }
        let cloud = ApprovingPhone(phone: phone, board: ApprovalBoard(server: original.server))
        _ = try await cloud.resolve()
        return phone
    }

    private func repair(_ phone: RestorePhone) async throws -> EncryptionSession {
        let offer = try await phone.resolve()
        #expect(offer.session == nil)
        #expect(await phone.server.attempts.isEmpty)
        guard case .repair(let request) = offer.state.phase else { throw RestoreError.unexpected }
        let restored = try await phone.resolve(.repair(request))
        #expect(restored.state.phase == .ready)
        #expect(restored.verifiedDirectory != nil)
        return try #require(restored.session)
    }
}
