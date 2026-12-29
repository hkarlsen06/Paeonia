import Foundation
import Testing
@testable import PaeoniaApp

/// A change to free or busy waits in the App Group until the server has it, and only the account
/// that made it ever sends it.
struct TalkStatusOutboxTests {
    private final class Gateway: MemberStatusGateway, @unchecked Sendable {
        private(set) var sent: [TalkStatusChange] = []

        func reportBattery(_: OwnBatteryReport) -> Bool { true }
        func refreshPartnerStatus() {}
        func setSharesBattery(_ shares: Bool) -> Bool { shares }

        func setTalkStatus(_ change: TalkStatusChange) -> TalkStatus {
            sent.append(change)
            return TalkStatus(busy: change.busy, busyUntil: change.until)
        }

        func readings() -> AsyncStream<PartnerStatusReading?> { AsyncStream { $0.finish() } }
    }

    private let change = TalkStatusChange(
        busy: true, until: nil, source: .focus, setAt: Date(timeIntervalSince1970: 1_800_000_000))

    private func withOutbox(_ body: (TalkStatusOutbox) async throws -> Void) async throws {
        let name = "TalkStatusOutboxTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(TalkStatusOutbox(defaults: defaults))
    }

    @Test func theAccountThatMadeAChangeSendsIt() async throws {
        try await withOutbox { outbox in
            let gateway = Gateway()
            outbox.save(change, for: "user_a")

            await outbox.flush(using: gateway, accountID: "user_a")

            #expect(gateway.sent == [change])
            #expect(outbox.pending(for: "user_a") == nil)
        }
    }

    @Test func aChangeAnotherAccountMadeIsDroppedUnsent() async throws {
        try await withOutbox { outbox in
            let gateway = Gateway()
            // A Focus changed while A was signed in, and B signed in before the app sent it.
            outbox.save(change, for: "user_a")
            #expect(outbox.pending(for: "user_b") == nil)

            await outbox.flush(using: gateway, accountID: "user_b")

            #expect(gateway.sent.isEmpty)
            #expect(outbox.pending(for: "user_a") == nil)
        }
    }

    /// iOS runs the Focus filter with its defaults when a Focus ends and once after a restart, so a filter
    /// nobody set must not say busy.
    @Test func aFocusFilterNobodySetDoesNotSayBusy() {
        #expect(ShowBusyFocusFilter().showsBusy == nil)
    }

    /// Someone can turn busy off by hand while the Focus runs, and 1.1 kept no note of what the Focus said.
    @Test func theFirstLookAtAFocusNeverTurnsBusyOn() {
        #expect(!ShowBusyFocusFilter.missed(isBusy: true, lastSaid: nil))
        #expect(ShowBusyFocusFilter.missed(isBusy: false, lastSaid: nil))
        #expect(ShowBusyFocusFilter.missed(isBusy: true, lastSaid: false))
        #expect(!ShowBusyFocusFilter.missed(isBusy: true, lastSaid: true))
    }
}
