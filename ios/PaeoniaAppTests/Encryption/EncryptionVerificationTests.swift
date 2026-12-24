import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionVerificationTests {
    @Test func onlyTheSamePairOfAccountsCanKeepAnUnfinishedCheck() async throws {
        let phones = try await RestorePair()
        let first = try await phones.alice.resolve().state
        let pending = try #require(first.verificationScope)
        #expect(try await phones.alice.resolve().state.verificationScope == pending)
        let same = try await phones.alice.directory().activePair()
        let differentCouple = VerifiedPair(coupleID: UUID(), own: same.own, peer: same.peer, epochs: [])
        #expect(EncryptionAccessState.VerificationScope(differentCouple) != pending)

        _ = try await phones.confirm()
        #expect(try await phones.alice.resolve().state.verificationScope == nil)
        let fresh = RestorePhone(user: phones.bob.user, peer: phones.alice.user, server: phones.server)
        let reset = try await fresh.resolve(.startOver)
        #expect(reset.state.automaticCheck == nil)
        let changed = try await phones.alice.resolve().state
        #expect(changed.phase == first.phase)
        #expect(changed.change == .partner)
        let after = try #require(changed.verificationScope)
        #expect(after != pending)

        guard case let .verify(code) = reset.state.phase else {
            throw RestoreError.unexpected
        }
        let waiting = try await phones.alice.resolve(.verify(code: code)).state
        guard case .awaitingConfirmation = waiting.phase else { throw RestoreError.unexpected }
        #expect(waiting.verificationScope == after)
        #expect(waiting.automaticCheck == nil)
        #expect(waiting.checkedPair == nil)
    }

    @Test func theOtherPhoneAndDirectoryCannotChooseTheCodeDisplayedHere() async throws {
        let phones = try await RestorePair()
        let pair = try await phones.alice.directory().activePair()
        let mine = try pair.code(from: pair.own.userID)
        let theirs = try pair.code(from: pair.peer.userID)
        _ = try await phones.confirm()
        let current = try await phones.alice.directory().activePair()
        let differentKey = try PersonalArchive.fresh(userID: pair.peer.userID).account
        let other = VerifiedPair(coupleID: UUID(), own: pair.own, peer: differentKey, epochs: [])
        #expect(try other.code(from: pair.own.userID) == mine)
        #expect(throws: ContentProtectionError.unverified) { try other.confirm(theirs) }
        #expect(throws: ContentProtectionError.unverified) { try current.confirm(mine) }
        _ = try await phones.bob.resolve(.rotate)
        let afterRemoval = try await phones.alice.directory().activePair()
        #expect(try afterRemoval.code(from: pair.own.userID) == mine)
        #expect(throws: ContentProtectionError.unverified) { try afterRemoval.confirm(theirs) }
        #expect(throws: ContentProtectionError.wrongContext) { try current.code(from: UUID()) }
        _ = try await phones.confirmRotation(by: phones.bob)
    }
}
