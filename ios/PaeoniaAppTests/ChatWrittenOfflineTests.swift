// Only a simulator's throwaway test host may hold the shared caches that a purge clears.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

/// A chat message written without a network. Nothing of it has left the phone, however often the queue looked at it.
@MainActor
struct ChatWrittenOfflineTests {
    typealias Place = ChatAfterLapseTests.Place

    @Test(arguments: LapsePhone.Writing.allCases, [Place.ongoing, .newQuestion])
    func itGoesWhenTheNetworkIsBackUnlessItWasDeleted(writing: LapsePhone.Writing, place: Place) async throws {
        for isDeleted in [true, false] {
            let phone = try LapsePhone()
            defer { phone.cleanUp() }
            let subject = place.subject
            let message = try await phone.write(writing, in: subject, hoursAgo: 1, isFirst: place != .ongoing)
            for _ in 0 ..< 2 { try await phone.drainOffline() }
            let waiting = await phone.shown(in: subject)
            #expect(waiting.map(\.delivery) == [.sending])
            // The question then says "Cancel send", and not that the partner may have seen it.
            #expect(await phone.service.canCancelSend(ownerUserID: phone.owner, operationID: message.id))

            if isDeleted {
                #expect(try await phone.takeBack(waiting[0]) == .cancelledBeforeSending)
                #expect(try await phone.isIdle())
            }
            for _ in 0 ..< 2 { try await phone.drain() }
            #expect(await phone.server.arrived == (isDeleted ? [] : [message.id]))
            #expect(await phone.shown(in: subject).map(\.delivery) == (isDeleted ? [] : [.sent]))
            #expect(try await phone.isIdle())
        }
    }

    /// Its day passed while it waited for the subscription. The phone knows that by itself, also without a network.
    @Test(arguments: [Place.ongoing, .newQuestion])
    func itIsNotSentAfterADayWithoutASubscription(place: Place) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = place.subject
        try await phone.write(.text, in: subject, hoursAgo: 25, isFirst: place != .ongoing)
        await phone.server.endSubscription()
        try await phone.drain()
        try await phone.meetsThePaywall()
        await phone.server.renew()
        try await phone.comesBack()

        try await phone.drainOffline()
        #expect(await phone.shown(in: subject).map(\.delivery) == [.failed])
        try await phone.drain()
        #expect(await phone.server.arrived.isEmpty)
        #expect(try await phone.isIdle())
    }
}
#endif
