import CoreLocation
import Foundation
import SwiftData

/// Publishes only the widget views of dates, battery, weather, clock and distance.
/// No partner name, coordinate, place, note or visit checklist crosses this boundary.
actor WidgetDetailsPublisher {
    static let shared = WidgetDetailsPublisher()

    private var generation: UInt64 = 0
    private let privacy = LocalPrivacyWriteGuard.shared

    func refresh() async {
        prepareFiles()
        guard let identity = try? PaeoniaEncryption.shared.requireIdentity(),
              let coupleID = identity.coupleID, let epoch = identity.epochID, identity.partnerID != nil,
              let container = PaeoniaAppGroup.containerURL, PaeoniaLocalStore.isReadable else { return }
        generation &+= 1
        let ticket = generation
        let token = privacy.token(ownerUserID: identity.userID)
        let store = PaeoniaLocalStore.shared.container
        let access = SwiftDataAccessSyncSnapshotRepository(container: store)
        guard let relationship = try? await access.load(ownerUserID: identity.userID)?.relationshipState,
              relationship.coupleID == coupleID, relationship.partnerUserID == identity.partnerID else { return }
        let queue = SwiftDataPendingSyncOperationRepository(container: store)
        let (dates, visits) = await Self.lists(for: identity, waiting: queue)
        let visibility = try? await SwiftDataLocationVisibilityRepository(container: store)
            .load(ownerUserID: identity.userID, coupleID: coupleID)
        let own = try? await SwiftDataOwnLocationSnapshotRepository(container: store)
            .load(ownerUserID: identity.userID, coupleID: coupleID)
        guard generation == ticket, !Task.isCancelled else { return }
        let now = Date()
        let old = previous(in: container, identity: identity)
        let calendar = Self.project(
            dates: dates ?? CoupleDates(), visits: visits ?? CoupleVisits(),
            identity: identity, old: previousDates(in: container, identity: identity) ?? old?.dates, now: now
        )
        var details = WidgetPrivateDetails(
            ownerID: identity.userID, coupleID: coupleID, epochID: epoch, updatedAt: now,
            startedOn: relationship.startedOn.flatMap(Self.day), dates: calendar,
            battery: old?.battery, knowsDates: dates != nil && visits != nil,
            hasUnopenedDates: Self.hasUnopened(dates),
            isLocationOff: visibility.map { !($0.viewerSharingEnabled && $0.partnerSharingEnabled) },
            needsLocationAccess: Self.needsAccess(CLLocationManager().authorizationStatus),
            isBatteryOff: old?.isBatteryOff
        )
        if let visibility, Self.permitsLocation(visibility, identity: identity, now: now) {
            details.distance = Self.distance(visibility, own: own)
            details.weather = old?.weather
            details.timeZoneID = old?.timeZoneID
            details.locationUpdatedAt = visibility.refreshedAt
        }
        publish(details, dates: Self.savedDates(details), identity: identity, token: token, container: container)
    }

    func update(_ status: PartnerStatusReading?, coupleID: UUID) {
        guard let identity = try? PaeoniaEncryption.shared.requireIdentity(),
              identity.coupleID == coupleID, let epoch = identity.epochID,
              let container = PaeoniaAppGroup.containerURL else { return }
        let token = privacy.token(ownerUserID: identity.userID)
        let old = previous(in: container, identity: identity)
        // Without a file from `refresh` the couple's dates are unknown, not none, so `knowsDates` stays nil.
        let empty = WidgetPrivateDetails(
            ownerID: identity.userID, coupleID: coupleID, epochID: epoch,
            updatedAt: .now, dates: .init(countdowns: [], birthdays: [])
        )
        let details = Self.applying(status, to: old ?? empty, now: .now)
        if old != details {
            publish(details, identity: identity, token: token, container: container)
        }
    }

    private func prepareFiles() {
        WidgetPreviewFiles.updateProtection()
        guard let container = PaeoniaAppGroup.containerURL else { return }
        SavedPartnerWeather.removeOld(in: container, now: .now)
    }

    /// The partner's weather from before the app restarted.
    func savedWeather(coupleID: UUID) -> LockScreenSnapshot.Weather? {
        guard let identity = try? PaeoniaEncryption.shared.requireIdentity(), identity.coupleID == coupleID,
              let container = PaeoniaAppGroup.containerURL else { return nil }
        return SavedPartnerWeather.load(in: container, owner: identity.userID, couple: coupleID, now: .now)
    }

    /// Keeps the partner's weather for the next start of the app. Nil forgets it.
    func saveWeather(_ weather: LockScreenSnapshot.Weather?, coupleID: UUID) {
        guard let container = PaeoniaAppGroup.containerURL else { return }
        guard let weather else {
            try? FileManager.default.removeItem(at: container.appending(path: SavedPartnerWeather.path))
            return
        }
        guard let identity = try? PaeoniaEncryption.shared.requireIdentity(), identity.coupleID == coupleID
        else { return }
        try? privacy.write(ownerUserID: identity.userID, token: privacy.token(ownerUserID: identity.userID)) {
            guard try PaeoniaEncryption.shared.requireIdentity() == identity else { return }
            try SavedPartnerWeather(ownerID: identity.userID, coupleID: coupleID, weather: weather).store(in: container)
        }
    }

    private func previous(in container: URL, identity: EncryptionIdentity) -> WidgetPrivateDetails? {
        guard let old = WidgetPrivateDetails.load(in: container),
              old.ownerID == identity.userID, old.coupleID == identity.coupleID,
              old.epochID == identity.epochID else { return nil }
        return old
    }

    private func previousDates(in container: URL, identity: EncryptionIdentity) -> LockScreenSnapshot.Dates? {
        guard let saved = WidgetSavedDates.load(in: container),
              saved.ownerID == identity.userID, saved.coupleID == identity.coupleID else { return nil }
        return saved.dates
    }

    /// `dates` is nil when this write has nothing new to say about them. The saved ones then stay.
    private func publish(
        _ details: WidgetPrivateDetails, dates: WidgetSavedDates? = nil, identity: EncryptionIdentity,
        token: LocalPrivacyWriteGuard.Token, container: URL
    ) {
        try? privacy.write(ownerUserID: identity.userID, token: token) {
            guard WidgetSyncIdentityStore.shared.load().currentUserID == identity.userID else { return }
            do {
                try WidgetPayloadFileLock.withExclusiveAccess(in: container) {
                    guard try PaeoniaEncryption.shared.requireIdentity() == identity else { return }
                    Self.store(details, dates: dates, in: container)
                }
            } catch is WidgetPayloadFileLock.Busy {
                // These details may withdraw a location the older file still shows. Remove it.
                try WidgetPayloadFileLock.removing(in: container, waitingAtMost: .zero) {
                    guard try PaeoniaEncryption.shared.requireIdentity() == identity else { return }
                    Self.removeOutdated(details, in: container)
                }
            }
        }
    }
}

extension WidgetDetailsPublisher {
    /// Run this only while the writer owns the session and the file lock. With App lock on, a locked phone
    /// refuses both writes. The details are then removed, because the new ones may take back a location the
    /// old ones still show. The saved dates stay for as long as they may.
    nonisolated static func store(
        _ details: WidgetPrivateDetails, dates: WidgetSavedDates?, in container: URL,
        write: (Data, URL, URL) throws -> Void = WidgetProjection.write
    ) {
        let url = container.appending(path: WidgetPrivateDetails.path)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if let dates {
                try write(JSONEncoder().encode(dates), container.appending(path: WidgetSavedDates.path), container)
            }
            try write(JSONEncoder().encode(details), url, container)
        } catch {
            removeOutdated(details, in: container)
        }
    }

    /// Removes the saved details when `details` can't replace them. 1.0.2 kept the couple's dates only in
    /// there, and right after an update the phone can still be locked. So until the dates have a file of their
    /// own, the details go only while they can show a location that is off now, which is for an hour at most.
    nonisolated private static func removeOutdated(_ details: WidgetPrivateDetails, in container: URL) {
        let files = FileManager.default
        let url = container.appending(path: WidgetPrivateDetails.path)
        let saved = (try? files.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let canShowLocation = saved.map { Date().timeIntervalSince($0) < 3_600 } ?? true
        guard files.fileExists(atPath: container.appending(path: WidgetSavedDates.path).path)
            || (details.isLocationOff == true && canShowLocation) else { return }
        try? files.removeItem(at: url)
    }

    /// The couple's lists as the app shows them: what the server last sent, with this person's changes that
    /// wait to be sent. Nil is a list this phone has not read.
    nonisolated static func lists(
        for identity: EncryptionIdentity, dates: FileCoupleDatesCache = .shared, visits: FileVisitsCache = .shared,
        waiting queue: any PendingSyncOperationPersisting
    ) async -> (dates: CoupleDates?, visits: CoupleVisits?) {
        let ownerUserID = identity.userID
        func waiting(_ kinds: [SyncPendingOperationKind]) async -> [PendingSyncOperationSnapshot] {
            var found: [PendingSyncOperationSnapshot] = []
            for kind in kinds {
                found += await (try? queue.inFlightOperations(ownerUserID: ownerUserID, kind: kind)) ?? []
            }
            // Without a connection the queue also returns what this person made for a former partner.
            return found.filter { $0.isVisible(to: identity) }
                .sorted { $0.operation.clientSequence < $1.operation.clientSequence }
        }
        // The queue first. A change that is sent meanwhile is then in the list too, and twice does no harm.
        let dateWrites = await waiting(CoupleDatesWrite.operationKinds).compactMap(CoupleDatesWrite.init)
        let visitWrites = await waiting(VisitsWrite.operationKinds).compactMap(VisitsWrite.init)
        return await (
            dates.savedDates(ownerUserID: ownerUserID)?.applying(dateWrites),
            visits.savedState(ownerUserID: ownerUserID)?.visits.applying(visitWrites)
        )
    }

    /// The dates for their own file, or nil when the app has not read both lists. An empty list is saved too,
    /// so a deleted date goes away.
    nonisolated static func savedDates(_ details: WidgetPrivateDetails) -> WidgetSavedDates? {
        guard details.knowsDates == true else { return nil }
        return WidgetSavedDates(
            ownerID: details.ownerID, coupleID: details.coupleID, savedAt: details.updatedAt,
            startedOn: details.startedOn, dates: details.dates,
            hasUnopenedDates: details.hasUnopenedDates ?? false
        )
    }

    /// Whether the couple has a countdown that this phone can't open, so the widgets never see it.
    nonisolated static func hasUnopened(_ dates: CoupleDates?) -> Bool {
        dates?.countdowns.contains { $0.unreadable == true } ?? false
    }

    /// Someone can share their location in Paeonia and still have it off for the app in iOS Settings.
    nonisolated static func needsAccess(_ status: CLAuthorizationStatus) -> Bool {
        status != .authorizedAlways && status != .authorizedWhenInUse
    }

    /// The partner's battery, and what their phone says about where they are. Nil after a failed answer.
    nonisolated static func applying(
        _ status: PartnerStatusReading?, to old: WidgetPrivateDetails, now: Date
    ) -> WidgetPrivateDetails {
        var details = old
        details.battery = status?.battery
        details.isBatteryOff = status.map { $0.battery == nil }
        if let status, status.weatherFixID != nil {
            details.timeZoneID = status.partnerTimeZoneID
            details.weather = status.weather
            details.locationUpdatedAt = now
            details.isLocationOff = false
        } else {
            details.timeZoneID = nil
            details.weather = nil
            details.distance = nil
            details.locationUpdatedAt = nil
        }
        return details
    }

    nonisolated static func permitsLocation(
        _ visibility: LocationVisibilitySnapshot, identity: EncryptionIdentity, now: Date
    ) -> Bool {
        visibility.ownerUserID == identity.userID && visibility.viewerUserID == identity.userID
            && visibility.coupleID == identity.coupleID && visibility.partnerUserID == identity.partnerID
            && visibility.viewerSharingEnabled && visibility.partnerSharingEnabled
            && visibility.visibilityState == .visible && visibility.pausedUntil(at: now) == nil
            && !visibility.partnerLocationIsStale && (0..<3_600).contains(now.timeIntervalSince(visibility.refreshedAt))
    }

    nonisolated private static func distance(
        _ visibility: LocationVisibilitySnapshot, own: OwnLocationSnapshot?
    ) -> LockScreenSnapshot.Distance? {
        guard let other = visibility.partnerLocation, let own,
              own.ownerUserID == visibility.ownerUserID, own.coupleID == visibility.coupleID else { return nil }
        guard [own.location, other].allSatisfy({
            (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude)
        }) else { return nil }
        let here = CLLocation(latitude: own.location.latitude, longitude: own.location.longitude)
        let there = CLLocation(latitude: other.latitude, longitude: other.longitude)
        let meters = here.distance(from: there)
        guard meters.isFinite, meters >= 0 else { return nil }
        return .init(meters: meters, asOf: min(own.location.capturedAt, other.capturedAt))
    }

    nonisolated static func project(
        dates: CoupleDates, visits: CoupleVisits, identity: EncryptionIdentity,
        old: LockScreenSnapshot.Dates?, now: Date
    ) -> LockScreenSnapshot.Dates {
        let countdowns = dates.countdowns.compactMap { item -> LockScreenSnapshot.DatedCountdown? in
            guard let target = day(item.targetDate),
                  (1...CustomCountdown.maxTitleLength).contains(item.title.unicodeScalars.count) else { return nil }
            let id = item.id.uuidString.lowercased()
            let firstSeen = old?.countdowns.first { $0.id == id }?.createdAt ?? now
            return .init(id: id, title: item.title, targetDate: target, repeats: item.repeats, createdAt: firstSeen)
        }
        let birthdays = dates.birthdays.compactMap { userID, value -> LockScreenSnapshot.Birthday? in
            guard userID == identity.userID || userID == identity.partnerID, let birthday = day(value) else {
                return nil
            }
            return .init(isMine: userID == identity.userID, birthday: birthday)
        }
        let today = LockScreenCalendarDate(containing: now, in: .current)
        let future = visits.visits.compactMap { visit -> LockScreenSnapshot.DatedVisit? in
            guard let start = day(visit.startDate), let end = day(visit.endDate),
                  end >= today, end >= start else { return nil }
            let id = visit.id.uuidString.lowercased()
            let firstSeen = old?.visits.first { $0.id == id }?.createdAt ?? now
            return .init(id: id, startDate: start, endDate: end, createdAt: firstSeen)
        }
        return .init(countdowns: countdowns, birthdays: birthdays, visits: future)
    }

    nonisolated private static func day(_ raw: String) -> LockScreenCalendarDate? {
        let calendar = Calendar(identifier: .gregorian)
        guard raw.utf8.count == 10, raw.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil,
              let day = LockScreenCalendarDate(raw), let date = day.startOfDay(in: calendar),
              day == LockScreenCalendarDate(containing: date, in: calendar) else { return nil }
        return day
    }
}
