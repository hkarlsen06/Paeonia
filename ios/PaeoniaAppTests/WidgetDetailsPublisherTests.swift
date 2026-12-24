import CoreLocation
import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetDetailsPublisherTests {
    private let owner = UUID()
    private let partner = UUID()
    private let couple = UUID()

    private var identity: EncryptionIdentity {
        .init(userID: owner, deviceID: UUID(), coupleID: couple, partnerID: partner, epochID: UUID())
    }

    @Test func locationRequiresCurrentMutualSharingAndAMatchingActivePair() {
        let now = Date()
        let identity = identity
        func allows(
            ownerID: UUID? = nil, partnerID: UUID? = nil, coupleID: UUID? = nil,
            state: PartnerLocationVisibilityState = .visible, me: Bool = true,
            them: Bool = true, stale: Bool = false, paused: Bool = false, age: TimeInterval = 0
        ) -> Bool {
            let visibility = LocationVisibilitySnapshot(
                ownerUserID: ownerID ?? owner, coupleID: coupleID ?? couple, viewerUserID: owner,
                partnerUserID: partnerID ?? partner, visibilityState: state,
                viewerSharingEnabled: me, partnerSharingEnabled: them,
                partnerLocation: .init(latitude: 34, longitude: 57, capturedAt: now),
                partnerLocationIsStale: stale, updatedAt: now, refreshedAt: now.addingTimeInterval(-age),
                viewerPausedUntil: paused ? now.addingTimeInterval(60) : nil
            )
            return WidgetDetailsPublisher.permitsLocation(visibility, identity: identity, now: now)
        }
        #expect(allows())
        #expect(!allows(ownerID: UUID()))
        #expect(!allows(partnerID: UUID()))
        #expect(!allows(coupleID: UUID()))
        #expect(!allows(state: .relationshipEnded))
        #expect(!allows(state: .notSharing))
        #expect(!allows(state: .viewerPaused))
        #expect(!allows(me: false))
        #expect(!allows(them: false))
        #expect(!allows(stale: true))
        #expect(!allows(paused: true))
        #expect(!allows(age: 3_600))
    }

    @Test func calendarFiltersUnrelatedBirthdaysImpossibleDatesAndCompletedVisits() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z"))
        var dates = CoupleDates()
        let id = UUID()
        dates.countdowns = [
            .init(id: id, title: "Private countdown", targetDate: "2028-02-29"),
            .init(id: UUID(), title: "Invalid leap day", targetDate: "2029-02-29"),
            .init(id: UUID(), title: "Overflow", targetDate: "9223372036854775807-03-01"),
        ]
        dates.birthdays = [owner: "1995-10-10", partner: "1991-11-11", UUID(): "1999-09-09"]
        var visits = CoupleVisits()
        visits.visits = [
            .init(id: UUID(), startDate: "2026-02-01", endDate: "2026-02-03"),
            .init(id: UUID(), startDate: "2025-02-01", endDate: "2025-02-02"),
            .init(id: UUID(), startDate: "2026-02-03", endDate: "2026-02-01"),
        ]
        let result = WidgetDetailsPublisher.project(
            dates: dates, visits: visits, identity: identity, old: nil, now: now
        )
        #expect(result.countdowns.map(\.id) == [id.uuidString.lowercased()])
        #expect(result.birthdays.filter(\.isMine).count == 1)
        #expect(result.birthdays.count == 2)
        #expect(result.visits.count == 1)
        let again = WidgetDetailsPublisher.project(
            dates: dates, visits: visits, identity: identity, old: result, now: now.addingTimeInterval(100)
        )
        #expect(again.countdowns.first?.createdAt == now)
        #expect(again.visits.first?.createdAt == now)
    }

    @Test func aListThisPhoneCouldNotReadIsNotAnEmptyList() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func knows() async -> Bool {
            // A new cache each time, as after a launch, so it reads the files.
            let dates = await FileCoupleDatesCache(directoryURL: folder.appending(path: "dates"))
                .savedDates(ownerUserID: owner)
            let visits = await FileVisitsCache(directoryURL: folder.appending(path: "visits"))
                .savedState(ownerUserID: owner)?.visits
            return snapshot(dates, visits).knowsDates
        }
        #expect(await !knows())
        await FileCoupleDatesCache(directoryURL: folder.appending(path: "dates"))
            .save(CoupleDates(), ownerUserID: owner)
        #expect(await !knows())
        await FileVisitsCache(directoryURL: folder.appending(path: "visits")).save(CoupleVisits(), ownerUserID: owner)
        #expect(await knows())
        let file = try #require(FileManager.default.contentsOfDirectory(
            at: folder.appending(path: "dates"), includingPropertiesForKeys: nil
        ).first)
        try Data("damaged".utf8).write(to: file)
        #expect(await !knows())
    }

    /// Also when the couple has a countdown that is over. The widget has nothing to show for that one.
    @Test func aCountdownThisPhoneCannotOpenIsNotAnEmptyList() {
        let over = CustomCountdown(id: UUID(), title: "Our trip", targetDate: "2020-02-29")
        let unopened = CustomCountdown(id: UUID(), title: "", targetDate: "2090-02-28", unreadable: true)
        func shown(_ countdowns: [CustomCountdown]) -> (isEmpty: Bool, asksForADate: Bool) {
            var dates = CoupleDates()
            dates.countdowns = countdowns
            let snapshot = self.snapshot(dates, CoupleVisits())
            let today = LockScreenCalendarDate(containing: Date(), in: .current)
            return (LockScreenDates.items(in: snapshot.dates, today: today).isEmpty, snapshot.knowsDates)
        }
        #expect(shown([]) == (true, true))
        #expect(shown([over]) == (true, true))
        #expect(shown([unopened]) == (true, false))
        #expect(shown([over, unopened]) == (true, false))
    }

    /// The app shows a change at once, also without a connection, so the widgets must too.
    @MainActor @Test func aChangeThatWaitsToBeSentReachesTheWidgets() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dates = FileCoupleDatesCache(directoryURL: folder.appending(path: "dates"))
        let visits = FileVisitsCache(directoryURL: folder.appending(path: "visits"))
        let store = try PaeoniaLocalStore(inMemory: true).container
        // The app started without a connection. The queue then knows the couple only from what the phone saved.
        try await SwiftDataAccessSyncSnapshotRepository(container: store, profilePhotoCache: nil)
            .save(.testPaired(ownerUserID: owner, coupleID: couple))
        let queue = SwiftDataPendingSyncOperationRepository(container: store)
        func lists() async -> (dates: CoupleDates?, visits: CoupleVisits?) {
            await WidgetDetailsPublisher.lists(for: identity, dates: dates, visits: visits, waiting: queue)
        }
        let operations = DeveloperScenarioOperationProvider()
        let model = CoupleDatesViewModel(cache: dates, pendingOperationStore: queue, operationProvider: operations)
        await model.configure(ownerUserID: owner)
        #expect(await model.saveCountdown(id: nil, title: "Our trip", on: Date()))
        // A list this phone has not read stays unknown.
        #expect(await lists().dates == nil)

        await dates.save(CoupleDates(), ownerUserID: owner)
        await visits.save(CoupleVisits(), ownerUserID: owner)
        #expect(await lists().dates?.countdowns.map(\.title) == ["Our trip"])
        let plan = VisitsViewModel(cache: visits, pendingOperationStore: queue, operationProvider: operations)
        await plan.configure(ownerUserID: owner)
        #expect(await plan.saveVisit(id: nil, from: Date(), to: Date(), place: nil))
        #expect(await lists().visits?.visits.count == 1)

        let id = try #require(await lists().dates?.countdowns.first?.id)
        await model.configure(ownerUserID: owner)
        #expect(await model.deleteCountdown(id: id))
        #expect(await lists().dates == CoupleDates())
    }

    /// Someone can share their location in Paeonia and have it off for the app in iOS Settings.
    @Test func onlyAPhoneWithoutLocationAccessIsAskedToTurnItOn() {
        #expect([.denied, .restricted, .notDetermined].allSatisfy(WidgetDetailsPublisher.needsAccess))
        #expect(![.authorizedAlways, .authorizedWhenInUse].contains(where: WidgetDetailsPublisher.needsAccess))

        // Both share. The distance is missing because iOS says no, or because one of them has paused.
        let now = Date()
        var details = WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now,
            dates: .init(countdowns: [], birthdays: []), isLocationOff: false, needsLocationAccess: true
        )
        #expect(merged(details, now: now).distanceStatus == .unavailable)
        // The partner still shares, so their weather is only old.
        #expect(merged(details, now: now).weatherStatus(at: now) == .tooOld)
        let next = WidgetDetailsPublisher.applying(reading(now, sharesLocation: true), to: details, now: now)
        #expect(merged(next, now: now).distanceStatus == .unavailable)
        let day = now.addingTimeInterval(86_400)
        #expect(merged(details, now: now).redactingExpiredDetails(at: day).distanceStatus == .tooOld)
        details.needsLocationAccess = false
        #expect(merged(details, now: now).distanceStatus == .tooOld)
    }

    @Test func aBatteryUpdateSaysNothingAboutTheDates() {
        let now = Date()
        let empty = WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now.addingTimeInterval(-60),
            dates: .init(countdowns: [], birthdays: [])
        )
        let first = WidgetDetailsPublisher.applying(reading(now, sharesLocation: false), to: empty, now: now)
        #expect(first.battery?.level == 40)
        #expect(first.updatedAt == empty.updatedAt)
        #expect(first.knowsDates == nil)
        #expect(first.isLocationOff == nil)
        var known = empty
        known.knowsDates = true
        known.isLocationOff = true
        let next = WidgetDetailsPublisher.applying(reading(now, sharesLocation: true), to: known, now: now)
        #expect(next.updatedAt == empty.updatedAt)
        #expect(next.knowsDates == true)
        #expect(next.isLocationOff == false)
        #expect(next.isBatteryOff == false)

        // Losing the connection clears the battery, and says nothing about whether the partner shares it.
        let failed = WidgetDetailsPublisher.applying(nil, to: next, now: now)
        #expect(failed.battery == nil)
        #expect(failed.isBatteryOff == nil)
        var off = reading(now, sharesLocation: false)
        off.battery = nil
        #expect(WidgetDetailsPublisher.applying(off, to: next, now: now).isBatteryOff == true)
    }

    /// A locked phone refuses both writes. The older details can still show a location that the new ones
    /// take back, so they must go. The dates stay.
    @Test func aWriteTheLockedPhoneRefusesRemovesTheLocationAndKeepsTheDates() throws {
        let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let now = Date()
        var details = WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now,
            dates: .init(countdowns: [], birthdays: [
                .init(isMine: true, birthday: .init(year: 1_998, month: 4, day: 3))
            ]),
            distance: .init(meters: 900_000, asOf: now), timeZoneID: "Asia/Tokyo", locationUpdatedAt: now,
            knowsDates: true, isLocationOff: false
        )
        WidgetDetailsPublisher.store(details, dates: WidgetDetailsPublisher.savedDates(details), in: container)
        let first = try #require(WidgetSavedDates.load(in: container))
        #expect(first.dates == details.dates)
        #expect(WidgetPrivateDetails.load(in: container)?.distance != nil)

        details.updatedAt = now.addingTimeInterval(60)
        details.distance = nil
        details.locationUpdatedAt = nil
        details.isLocationOff = true
        WidgetDetailsPublisher.store(
            details, dates: WidgetDetailsPublisher.savedDates(details), in: container,
            write: { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
        )
        #expect(WidgetPrivateDetails.load(in: container) == nil)
        #expect(WidgetSavedDates.load(in: container) == first)
    }

    @Test func onlyListsTheAppHasReadStartTheClock() {
        let now = Date()
        var details = WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now,
            dates: .init(countdowns: [], birthdays: [])
        )
        // The file a battery update makes when there is none, a list the app could not read, and an empty list.
        #expect(WidgetDetailsPublisher.savedDates(details) == nil)
        details.knowsDates = false
        #expect(WidgetDetailsPublisher.savedDates(details) == nil)
        details.knowsDates = true
        #expect(WidgetDetailsPublisher.savedDates(details)?.savedAt == now)

        // A battery update an hour later brings no dates, so the saved ones and their clock stay as they are.
        let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        WidgetDetailsPublisher.store(details, dates: WidgetDetailsPublisher.savedDates(details), in: container)
        let hour = now.addingTimeInterval(3_600)
        let next = WidgetDetailsPublisher.applying(reading(hour, sharesLocation: false), to: details, now: hour)
        WidgetDetailsPublisher.store(next, dates: nil, in: container)
        #expect(WidgetPrivateDetails.load(in: container)?.battery?.level == 40)
        #expect(WidgetSavedDates.load(in: container)?.savedAt == now)
    }

    /// What a widget gets after the app has read these lists. Nil is a list it could not read.
    private func snapshot(_ dates: CoupleDates?, _ visits: CoupleVisits?) -> LockScreenSnapshot {
        let now = Date()
        let shown = WidgetDetailsPublisher.project(
            dates: dates ?? CoupleDates(), visits: visits ?? CoupleVisits(), identity: identity, old: nil, now: now
        )
        return merged(WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now, dates: shown,
            knowsDates: dates != nil && visits != nil, hasUnopenedDates: WidgetDetailsPublisher.hasUnopened(dates)
        ), now: now)
    }

    private func merged(_ details: WidgetPrivateDetails, now: Date) -> LockScreenSnapshot {
        var server = LockScreenTestSupport.snapshot()
        server.coupleID = couple
        return details.merged(into: LockScreenCache(fetchedAt: now, snapshot: server), owner: owner, now: now).snapshot
    }

    private func reading(_ now: Date, sharesLocation: Bool) -> PartnerStatusReading {
        PartnerStatusReading(
            sharesBattery: true, battery: .init(level: 40, charging: false, reportedAt: now), weather: nil,
            partnerTimeZoneID: nil, weatherFixID: sharesLocation ? UUID() : nil
        )
    }
}
