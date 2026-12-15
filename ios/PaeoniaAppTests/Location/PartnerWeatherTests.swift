import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PartnerWeatherTests {
    private actor Lookup {
        var requested: [UUID] = []
        var returned: [UUID] = []
        private var callbacks: [UUID: CheckedContinuation<Void, Never>] = [:]

        func load(_ id: UUID) async -> LockScreenSnapshot.Weather {
            requested.append(id)
            // Simulate a service which still returns a value after cancellation.
            await withCheckedContinuation { callbacks[id] = $0 }
            returned.append(id)
            return .init(
                temperatureC: 11, condition: "cloudy", symbol: "cloud", isDaylight: true, reportedAt: .now
            )
        }

        func finish(_ id: UUID) {
            callbacks.removeValue(forKey: id)?.resume()
        }
    }

    private nonisolated struct Gateway: MemberStatusGateway {
        let events = AsyncStream<PartnerStatusReading?>.makeStream()
        let lookup = Lookup()

        func readings() -> AsyncStream<PartnerStatusReading?> { events.stream }
        func weather(for fixID: UUID) async -> LockScreenSnapshot.Weather? { await lookup.load(fixID) }
        func reportBattery(_: OwnBatteryReport) -> Bool { true }
        func refreshPartnerStatus() {}
        func setSharesBattery(_ shares: Bool) -> Bool { shares }
        func setTalkStatus(_: TalkStatusChange) -> TalkStatus { .free }

        func emit(_ fixID: UUID?) {
            events.continuation.yield(PartnerStatusReading(
                sharesBattery: true, battery: nil, weather: nil, partnerTimeZoneID: nil, weatherFixID: fixID
            ))
        }
    }

    private func wait(_ condition: @MainActor () async -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            try #require(ContinuousClock.now < end)
            await Task.yield()
        }
    }

    @Test func aChangedFixPauseAndSubscriptionFailureDiscardLateWeather() async throws {
        let gateway = Gateway()
        let model = PartnerStatusModel(
            gateway: gateway, sendBattery: { _ in }, followBatteryClosely: { _ in },
            saveWeatherMark: false, outbox: TalkStatusOutbox(defaults: nil), accountID: { nil }
        )
        let task = Task { await model.run(coupleID: UUID()) }
        defer { task.cancel() }
        let ids = [UUID(), UUID(), UUID()]
        gateway.emit(ids[0])
        try await wait { await gateway.lookup.requested == [ids[0]] }
        gateway.emit(ids[1])
        try await wait { await gateway.lookup.requested == Array(ids.prefix(2)) }
        await gateway.lookup.finish(ids[0])
        try await wait { await gateway.lookup.returned == [ids[0]] }
        #expect(model.reading?.weather == nil)
        gateway.emit(nil)
        try await wait { model.reading?.weatherFixID == nil }
        await gateway.lookup.finish(ids[1])
        try await wait { await gateway.lookup.returned == Array(ids.prefix(2)) }
        #expect(model.reading?.weather == nil)
        gateway.emit(ids[2])
        try await wait { await gateway.lookup.requested == ids }
        gateway.events.continuation.yield(nil)
        try await wait { model.reading?.weatherFixID == nil }
        await gateway.lookup.finish(ids[2])
        try await wait { await gateway.lookup.returned == ids }
        gateway.events.continuation.finish()
        await task.value
        #expect(model.reading?.weather == nil)
    }

    @Test func aFocusChangeCannotOverrideAnActiveManualChoiceOrANewerStatus() {
        let now = Date()
        let current = StoredTalkStatus(
            busy: true, busyUntil: now.addingTimeInterval(60), setAt: now.addingTimeInterval(-10), source: .manual
        )
        let focus = TalkStatusChange(busy: false, until: nil, source: .focus, setAt: now)
        let old = TalkStatusChange(busy: false, until: nil, source: .manual, setAt: now.addingTimeInterval(-11))
        let newer = TalkStatusChange(busy: false, until: nil, source: .manual, setAt: now)
        #expect(current.keepsStatus(over: focus, now: now))
        #expect(!current.keepsStatus(over: focus, now: now.addingTimeInterval(60)))
        #expect(current.keepsStatus(over: old, now: now.addingTimeInterval(60)))
        #expect(!current.keepsStatus(over: newer, now: now))
    }
}

extension PartnerWeatherTests {
    @Test func weatherRequiresTheSamePermissionAndLatestPositionBeforeAndAfterTheLookup() async throws {
        let id = UUID()
        let point = PartnerWeatherPoint(operationID: id, latitude: 59.91, longitude: 10.76)
        let changed = PartnerWeatherPoint(operationID: UUID(), latitude: 60, longitude: 11)
        let sample = LockScreenSnapshot.Weather(
            temperatureC: 8, condition: "rain", symbol: "cloud.rain", isDaylight: true, reportedAt: .now
        )
        for first in [nil, changed, point] {
            for last in [nil, changed, point] {
                var checks = 0
                var used: [PartnerWeatherPoint] = []
                let result = try await PartnerWeatherPoint.read(for: id) {
                    checks += 1
                    return checks == 1 ? first : last
                } lookup: { requested in
                    used.append(requested)
                    return sample
                }
                #expect(checks == (first == point ? 2 : 1))
                #expect(used == (first == point ? [point] : []))
                #expect(result == (first == point && last == point ? sample : nil))
            }
        }
    }

    @Test func aMapArrivingAfterStatusEnablesWeatherAndALocalPauseRemovesIt() async throws {
        let account = try EncryptionFixture.makePair().alice
        let me = try account.requireIdentity()
        let couple = try #require(me.coupleID)
        let store = InMemoryLocationVisibilityRepository()
        var published: [PartnerStatusReading?] = []
        let access = PartnerWeatherAccess(store: store, encryption: account) { published.append($0) }
        let id = UUID()
        let reading = PartnerStatusReading(
            sharesBattery: true, battery: nil, weather: nil, partnerTimeZoneID: nil, weatherFixID: id
        )
        await access.receive(reading, owner: me.userID, couple: couple)
        #expect(published.count == 1 && published[0]?.weatherFixID == nil)
        let row = LocationVisibilitySnapshot(
            ownerUserID: me.userID, coupleID: couple, viewerUserID: me.userID, partnerUserID: me.partnerID,
            visibilityState: .visible, viewerSharingEnabled: true, partnerSharingEnabled: true,
            partnerLocation: LocationPoint(latitude: 59, longitude: 10, capturedAt: .now),
            partnerLocationIsStale: false, updatedAt: .now, refreshedAt: .now
        )
        try await store.saveRemote(row, preservingLocalSharingChoiceIf: false)
        await access.refresh(owner: me.userID)
        #expect(published.count == 2 && published[1]?.weatherFixID == id)
        try await store.setViewerSharingEnabled(
            ownerUserID: me.userID, coupleID: couple, isEnabled: true,
            pausedUntil: Date().addingTimeInterval(600), updatedAt: .now
        )
        await access.refresh(owner: me.userID)
        #expect(published.count == 3 && published[2]?.weatherFixID == nil)
        account.lock()
        await access.refresh(owner: me.userID)
        #expect(published.count == 4 && published[3] == nil)
    }
}
