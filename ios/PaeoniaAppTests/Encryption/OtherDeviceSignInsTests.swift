import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct OtherDeviceSignInsTests {
    @MainActor
    private final class Provider {
        var signedIn = true
        var sessions = ["tablet", "here", "lost"]
        var ended: [String] = []
        var onEnd: (String) throws -> Void = { _ in }

        func make() -> OtherDeviceSignIns {
            OtherDeviceSignIns(stillCurrent: { self.signedIn }, listOthers: {
                self.sessions.map { id in
                    OtherDeviceSignIns.SignIn(id: id) {
                        try self.onEnd(id)
                        self.ended.append(id)
                        self.sessions.removeAll { $0 == id }
                    }
                }
            }, keeping: "here")
        }
    }

    @Test func activePhoneStaysSignedInAndRepeatedRemovalIsSafe() async throws {
        let provider = Provider()
        try await provider.make().endOthers()
        try await provider.make().endOthers()
        #expect(provider.ended == ["tablet", "lost"])
        #expect(provider.sessions == ["here"])
    }

    @Test func changingAccountsDuringRemovalStopsTheNextRequest() async {
        let provider = Provider()
        provider.onEnd = { [unowned provider] _ in provider.signedIn = false }
        await #expect(throws: OtherDeviceSignIns.Incomplete.self) { try await provider.make().endOthers() }
        #expect(provider.ended == ["tablet"])
        #expect(provider.sessions == ["here", "lost"])
    }

    @Test func sessionAddedDuringRevocationPreventsFalseSuccess() async {
        let provider = Provider()
        provider.onEnd = { [unowned provider] id in
            if id == "lost" { provider.sessions.append("another") }
        }
        await #expect(throws: OtherDeviceSignIns.Incomplete.self) { try await provider.make().endOthers() }
        #expect(provider.sessions == ["here", "another"])
    }

    @Test func aPartialFailureCanBeRetriedWithoutRepeatingSuccessfulRequests() async throws {
        let provider = Provider()
        provider.onEnd = { if $0 == "lost" { throw URLError(.networkConnectionLost) } }
        await #expect(throws: OtherDeviceSignIns.Incomplete.self) { try await provider.make().endOthers() }
        #expect(provider.sessions == ["here", "lost"])
        provider.onEnd = { _ in }
        try await provider.make().endOthers()
        #expect(provider.ended == ["tablet", "lost"])
    }
}
