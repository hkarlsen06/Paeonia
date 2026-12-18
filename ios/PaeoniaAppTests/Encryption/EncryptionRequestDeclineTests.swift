import Foundation
import Testing
@testable import PaeoniaApp

/// A new installation asks to get in, and the other side answers. The asking
/// device learns a decline from its directory and never takes a request that
/// ran out for one.
struct EncryptionRequestDeclineTests {
    @Test(arguments: [RecoveryScope.personal, .released])
    func aDeclineReachesTheAskingDeviceUntilItAsksAgain(_ scope: RecoveryScope) async throws {
        let asking = try await AskingPhone(scope)
        let waiting = try await asking.waitingRequest()
        _ = try await asking.approver.resolve(.decline(request: waiting))
        #expect(try await asking.approver.resolve().state.requests.isEmpty)

        let declined = try await asking.phone.resolve()
        #expect(declined.state.phase == .recovery(partnerAvailable: true))
        #expect(declined.state.declinedRequest == scope)
        #expect(declined.session == nil)
        // A later directory event must not hide it before the person acts.
        #expect(try await asking.phone.resolve().state.declinedRequest == scope)

        guard case .request(_, _, scope) = try await asking.phone.resolve(.request(scope)).state.phase else {
            throw RestoreError.unexpected
        }
        let again = try await asking.waitingRequest()
        #expect(again != waiting)
    }

    @Test func aRequestTheServerRefusesWithoutADeclineIsNotOne() async throws {
        let asking = try await AskingPhone(.personal)
        let waiting = try await asking.waitingRequest()
        // The server refuses a used, expired and declined request alike.
        await asking.board.consume(waiting)
        let ended = try await asking.phone.resolve()
        #expect(ended.state.phase == .recovery(partnerAvailable: true))
        #expect(ended.state.declinedRequest == nil)
    }
}

/// Bob's new installation, without his key, waiting for one approval.
private struct AskingPhone {
    let board: ApprovalBoard
    let phone: EncryptionCoordinator
    let approver: ApprovingPhone

    init(_ scope: RecoveryScope) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        board = ApprovalBoard(server: pair.server)
        let fresh = RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server)
        phone = ApprovingPhone(phone: fresh, board: board).coordinator()
        approver = ApprovingPhone(phone: scope == .personal ? pair.bob : pair.alice, board: board)
        try #require(try await phone.resolve().state.phase == .recovery(partnerAvailable: true))
        guard case .request(_, _, scope) = try await phone.resolve(.request(scope)).state.phase else {
            throw RestoreError.unexpected
        }
    }

    func waitingRequest() async throws -> UUID {
        let waiting = try await approver.resolve().state.requests
        try #require(waiting.count == 1)
        return try #require(waiting.first).id
    }
}
