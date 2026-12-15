import Testing
@testable import PaeoniaApp

nonisolated extension RestorePair {
    func confirmRotation(by owner: RestorePhone) async throws -> (alice: EncryptionSession, bob: EncryptionSession) {
        let partner = owner.user == alice.user ? bob : alice
        let waiting = try await owner.resolve()
        let checking = try await partner.resolve()
        guard case .awaitingConfirmation(let code) = waiting.state.phase,
              case .verify = checking.state.phase else { throw RestoreError.unexpected }
        try #require(waiting.state.automaticCheck == .continuity)
        try #require(checking.state.automaticCheck == nil)
        #expect(waiting.session?.identity.epochID == nil && checking.session?.identity.epochID == nil)
        let accepted = try await partner.resolve(.verify(code: code))
        try #require(accepted.state.phase == .ready)
        return try await (alice.ready(), bob.ready())
    }
}
