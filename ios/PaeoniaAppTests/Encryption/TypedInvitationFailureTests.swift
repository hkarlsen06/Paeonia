import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct TypedInvitationFailureTests {
    @Test
    func aRefusedResultStillLeavesTheManualCheck() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        try await scenario.deliver(scenario.send(.confirmation, from: phones.bob))
        _ = try await phones.bob.resolve()
        var altered = await phones.server.state
        try #require(altered.epochs.count == 1)
        altered.privateInvite?.typed?.confirmation?[11] ^= 1
        await phones.server.rewind(altered)
        await phones.server.refuseTypedMessages()
        for _ in 0..<2 {
            let inviter = try await phones.alice.resolve()
            guard case .verify = inviter.state.phase else {
                Issue.record("A refused result left the inviter without the manual check")
                return
            }
            #expect(inviter.session?.identity.epochID == nil)
        }
        #expect(await phones.server.state.epochs.first?.acceptedBy == nil)
    }
}
