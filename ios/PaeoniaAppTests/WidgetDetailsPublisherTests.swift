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
}
