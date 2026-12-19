import Foundation
import Testing
@testable import PaeoniaApp

/// What the live relay connection does when it can't get a ticket.
@MainActor
struct WidgetLiveConnectionTicketTests {
    /// After signing out, `widget:create_widget_live_ticket` failed with `notAuthenticated` and the
    /// connection asked again forever.
    @Test(arguments: [
        PaeoniaConvexError.notAuthenticated,
        PaeoniaConvexError.http(status: 403, body: ""),
        PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode, message: "refused"),
        ContentProtectionError.revoked,
    ] as [any Error])
    func aTicketRefusedForGoodStopsTheConnection(_ error: any Error) async {
        let asks = LockedBox(0)
        let unavailable = LockedBox(false)
        let connection = WidgetLiveConnection(coupleID: UUID(), ticketProvider: { _ in
            asks.mutate { $0 += 1 }
            throw error
        })
        connection.onUnavailable = { unavailable.mutate { $0 = true } }
        connection.start()
        defer { connection.stop() }

        #expect(await waitUntil { unavailable.value })
        #expect(asks.value == 1)
    }

    /// Keys that were changing refuse a ticket for now. The screen's next start asks again.
    @Test func aRefusedConnectionAsksAgainOnTheNextStart() async {
        let asks = LockedBox(0)
        let unavailable = LockedBox(0)
        let connection = WidgetLiveConnection(coupleID: UUID(), ticketProvider: { _ in
            asks.mutate { $0 += 1 }
            throw ContentProtectionError.locked
        })
        connection.onUnavailable = { unavailable.mutate { $0 += 1 } }
        connection.start()
        defer { connection.stop() }
        #expect(await waitUntil { unavailable.value == 1 })

        connection.start()

        #expect(await waitUntil { unavailable.value == 2 })
        #expect(asks.value == 2)
    }

    @Test func aNetworkErrorAsksForAnotherTicket() async {
        let asks = LockedBox(0)
        let unavailable = LockedBox(false)
        let connection = WidgetLiveConnection(coupleID: UUID(), ticketProvider: { _ in
            asks.mutate { $0 += 1 }
            throw URLError(.notConnectedToInternet)
        })
        connection.onUnavailable = { unavailable.mutate { $0 = true } }
        connection.start()
        defer { connection.stop() }

        #expect(await waitUntil(timeout: .seconds(3)) { asks.value >= 2 })
        #expect(!unavailable.value)
    }
}
