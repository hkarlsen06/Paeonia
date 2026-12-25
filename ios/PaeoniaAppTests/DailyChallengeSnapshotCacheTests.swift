import Foundation
import Testing
@testable import PaeoniaApp

// MARK: - Fixtures

private enum CacheTestIDs {
    static let ownerUserID = dailyFixedUUID("aaaa0000-0000-0000-0000-000000000000")
    static let otherUserID = dailyFixedUUID("bbbb0000-0000-0000-0000-000000000000")
    static let coupleDay = dailyFixedUUID("dddd0000-0000-0000-0000-000000000000")
    static let generatedAt = Date(timeIntervalSince1970: 1_782_450_000)
    static let answerDate = Date(timeIntervalSince1970: 1_782_455_000)
}

/// Builds a minimal `DailyChallengeRemoteSnapshotRow` with one question and one
/// answer for use across multiple cache tests.
private func sampleSnapshotRow() -> DailyChallengeRemoteSnapshotRow {
    let streakRow = CoupleStreakRow(
        currentCount: 7,
        longestCount: 12,
        lastQualifiedDate: "2026-06-26",
        restoreAvailable: false,
        restorableCount: 0,
        restoreDeadline: nil
    )

    return DailyChallengeRemoteSnapshotRow(
        questions: [dailyQuestionRow()],
        answerDetails: [],
        streak: streakRow,
        generatedAt: CacheTestIDs.generatedAt
    )
}

// MARK: - In-memory stand-in used in view-model tests

/// A thread-safe in-memory cache implementation for view-model seed tests.
/// Using `@unchecked Sendable` mirrors the pattern in `FileDailyAnswerMediaDraftStore`.
final class InMemoryDailyChallengeSnapshotCache: DailyChallengeSnapshotCaching, @unchecked Sendable {
    private var storage: [UUID: DailyChallengeRemoteSnapshotRow] = [:]

    func load(ownerUserID: UUID) -> DailyChallengeRemoteSnapshotRow? {
        storage[ownerUserID]
    }

    func save(_ row: DailyChallengeRemoteSnapshotRow, ownerUserID: UUID) {
        storage[ownerUserID] = row
    }

    func clearAll() {
        storage.removeAll()
    }
}

// MARK: - File cache tests

struct DailyChallengeSnapshotCacheTests {
    @Test func sharedTimeZoneSurvivesCacheAndControlsUnstartedDayDate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var row = sampleSnapshotRow()
        row.anchorTimeZoneID = "America/Los_Angeles"
        FileDailyChallengeSnapshotCache(directoryURL: directory).save(row, ownerUserID: CacheTestIDs.ownerUserID)
        let reopened = FileDailyChallengeSnapshotCache(directoryURL: directory)
        let cached = try #require(reopened.load(ownerUserID: CacheTestIDs.ownerUserID))
        let snapshot = cached.loadResult(currentUserID: CacheTestIDs.ownerUserID).snapshot
        #expect(snapshot.timeZone.identifier == "America/Los_Angeles")
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-11-04T01:00:00Z"))
        let unstarted = DailyChallengeSnapshot.empty(
            currentUserID: CacheTestIDs.ownerUserID, refreshedAt: instant, anchorTimeZoneID: snapshot.anchorTimeZoneID
        )
        #expect(unstarted.todayLocalDate == "2026-11-03")
    }

    @Test func authoredMediaTextSurvivesFileCacheAndDetailProjection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = sampleSnapshotRow()
        let detail = DailyAnswerDetailRow(
            coupleDayID: CacheTestIDs.coupleDay, instanceID: UUID(), answerUserID: CacheTestIDs.ownerUserID,
            answerID: UUID(), answeredAt: CacheTestIDs.answerDate, isOwnAnswer: true,
            canViewAnswer: true, textBody: "A separate caption", selectedUserID: nil, mediaAssetIDs: [UUID()],
            mediaAccessibilityText: "Vi ler sammen. En hund bjeffer."
        )
        let row = DailyChallengeRemoteSnapshotRow(
            questions: sample.questions, answerDetails: [detail], streak: sample.streak,
            generatedAt: sample.generatedAt, anchorTimeZoneID: "America/Los_Angeles"
        )
        FileDailyChallengeSnapshotCache(directoryURL: directory).save(row, ownerUserID: CacheTestIDs.ownerUserID)
        let reopened = FileDailyChallengeSnapshotCache(directoryURL: directory)
        let cached = try #require(reopened.load(ownerUserID: CacheTestIDs.ownerUserID)?.answerDetails.first)
        #expect(cached.detail.mediaAccessibilityText == "Vi ler sammen. En hund bjeffer.")
        #expect(cached.detail.textBody == "A separate caption")
        let clock = DailyChallengeLiveWriteClock()
        clock.updateMediaAlternative(
            answerID: detail.answerID, text: "Updated description", ownerUserID: CacheTestIDs.ownerUserID,
            since: clock.count(ownerUserID: CacheTestIDs.ownerUserID), cache: reopened
        )
        let updated = try #require(reopened.load(ownerUserID: CacheTestIDs.ownerUserID))
        #expect(updated.anchorTimeZoneID == row.anchorTimeZoneID)
        #expect(updated.answerDetails.first?.detail.mediaAccessibilityText == "Updated description")
    }

    @Test func loadForDifferentOwnerReturnsNil() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = FileDailyChallengeSnapshotCache(directoryURL: dir)
        let row = sampleSnapshotRow()

        cache.save(row, ownerUserID: CacheTestIDs.ownerUserID)

        // A different user must never see another user's cached relationship content.
        let loaded = cache.load(ownerUserID: CacheTestIDs.otherUserID)
        #expect(loaded == nil)
    }

    // MARK: clearAll

    @Test func clearAllRemovesCachedContent() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = FileDailyChallengeSnapshotCache(directoryURL: dir)
        cache.save(sampleSnapshotRow(), ownerUserID: CacheTestIDs.ownerUserID)

        // Confirm it was saved.
        #expect(cache.load(ownerUserID: CacheTestIDs.ownerUserID) != nil)

        cache.clearAll()

        // After clearing the whole directory, load must return nil.
        #expect(cache.load(ownerUserID: CacheTestIDs.ownerUserID) == nil)
    }

    // MARK: Corrupt / wrong-version payload

    @Test func corruptDataOnDiskReturnsNil() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(
            CacheTestIDs.ownerUserID.uuidString.lowercased() + ".json"
        )
        try Data("not valid json {{{{".utf8).write(to: fileURL)

        let cache = FileDailyChallengeSnapshotCache(directoryURL: dir)

        // Must fail soft — return nil, not crash.
        let loaded = cache.load(ownerUserID: CacheTestIDs.ownerUserID)
        #expect(loaded == nil)
    }
}

// MARK: - View-model seed tests

struct DailyChallengeViewModelSeedTests {
    @MainActor
    @Test func configureSeederFromCacheBeforeNetworkReturns() async throws {
        let cache = InMemoryDailyChallengeSnapshotCache()
        let cachedRow = sampleSnapshotRow()
        cache.save(cachedRow, ownerUserID: CacheTestIDs.ownerUserID)

        // The network service blocks until `loadProbe.release()` is called, so
        // we can observe the view model state between the cache seed and the
        // network return.
        let loadProbe = DailyChallengeSyncNudgeProbe()
        let networkSnapshot = makeDailySnapshot(rows: [dailyQuestionRow()])
        let service = RecordingDailyChallengeService(snapshots: [networkSnapshot], loadProbe: loadProbe)
        let viewModel = DailyChallengeViewModel(
            service: service,
            operationProvider: FixedDailyChallengeOperationProvider(),
            snapshotCache: cache
        )

        let configureTask = Task { @MainActor in
            await viewModel.configure(currentUserID: CacheTestIDs.ownerUserID)
        }

        // Wait until the service's load has been called (the cache seed ran and
        // the network fetch is in flight).
        while await service.loadCount == 0 {
            await Task.yield()
        }

        #expect(viewModel.snapshot.todayQuestion != nil,
            "Expected cache-seeded question before network returns")
        #expect(viewModel.snapshot.currentUserID == CacheTestIDs.ownerUserID)

        // Release the network load and let configure finish.
        await loadProbe.release()
        await configureTask.value

        // After configure finishes, the network result should be applied.
        #expect(viewModel.snapshot.todayQuestion?.id == networkSnapshot.todayQuestion?.id)
    }

    @MainActor
    @Test func differentUserGetsSeparateCacheAndDoesNotSeeCrossContent() async throws {
        // Save a row for ownerUserID. Then configure with otherUserID.
        let cache = InMemoryDailyChallengeSnapshotCache()
        let ownerRow = sampleSnapshotRow()
        cache.save(ownerRow, ownerUserID: CacheTestIDs.ownerUserID)

        let service = ImmediateDailyChallengeService(
            snapshot: .empty(currentUserID: CacheTestIDs.otherUserID)
        )
        let viewModel = DailyChallengeViewModel(
            service: service,
            operationProvider: FixedDailyChallengeOperationProvider(),
            snapshotCache: cache
        )

        await viewModel.configure(currentUserID: CacheTestIDs.otherUserID)

        // The other user must not see the owner's cached content.
        #expect(viewModel.snapshot.currentUserID == CacheTestIDs.otherUserID)
        // Empty because the cache has no entry for otherUserID, and the service
        // returns an empty snapshot.
        #expect(!viewModel.snapshot.hasAnyQuestions)
    }
}
