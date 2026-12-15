import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

@MainActor
struct ArchiveProjectionResetTests {
    private let owner = UUID()
    private let couple = UUID()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func compactionClearsSavedNamesAndBothPinsFromSQLiteAndItsJournal() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "history.store")
        let container = try store(ModelConfiguration(url: url, cloudKitDatabase: .none))
        let context = ModelContext(container)
        let mine = own(owner, couple)
        let theirs = partner(owner, couple)
        mine.latitude = 11.123456789123
        theirs.partnerLongitude = 31.68361912645
        let old = try legacySend(owner, couple)
        old.status = .succeeded
        let coordinates = [mine.latitude, try #require(theirs.partnerLongitude)]
        let markers = coordinates.map { withUnsafeBytes(of: $0.bitPattern.bigEndian) { Data($0) } }
            + [Data("Nickname".utf8), Data("Earlier".utf8), Data("43.000229879235".utf8), Data("legacy-hash".utf8)]
        context.insert(old)
        context.insert(mine)
        context.insert(theirs)
        context.insert(try access(owner, couple))
        try context.save()

        func files() throws -> [Data] {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(url.lastPathComponent) }
                .map { try Data(contentsOf: $0) }
        }
        let before = try files()
        for marker in markers { try #require(before.contains { $0.contains(marker) }) }
        try ArchiveProjectionReset.redact(owner: owner, couple: couple, in: context)
        try context.save()
        try LocalStoreCompaction.compact(container)
        let after = try files()
        #expect(after.contains { $0.contains(Data("archive-test-metadata".utf8)) })
        for marker in markers { #expect(!after.contains { $0.contains(marker) }) }
    }

    @Test func commitRemovesFixesAndNamesButKeepsConsentAndOtherOwners() throws {
        let container = try store()
        let context = ModelContext(container)
        let other = UUID()
        let unrelated = UUID()
        for (user, pair) in [(owner, couple), (other, couple), (owner, unrelated)] {
            context.insert(own(user, pair))
            context.insert(partner(user, pair))
        }
        context.insert(try access(owner, couple))
        context.insert(try access(other, couple))
        try context.save()

        try ArchiveProjectionReset.redact(owner: owner, couple: couple, in: context)
        context.rollback()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<LocalOwnLocationSnapshot>()) == 3)
        try ArchiveProjectionReset.redact(owner: owner, couple: couple, in: context)
        try context.save()
        let read = ModelContext(container)
        let ownRows = try read.fetch(FetchDescriptor<LocalOwnLocationSnapshot>())
        #expect(ownRows.count == 2)
        #expect(ownRows.allSatisfy { $0.ownerUserID != owner || $0.coupleID != couple })
        let partners = try read.fetch(FetchDescriptor<LocalLocationVisibilitySnapshot>())
        #expect(partners.count == 3)
        let row = try #require(partners.first { $0.ownerUserID == owner && $0.coupleID == couple })
        #expect(row.partnerLatitude == nil && row.partnerLongitude == nil)
        #expect(row.partnerAccuracyMeters == nil && row.partnerCapturedAt == nil && row.partnerLocationUpdatedAt == nil)
        #expect(!row.partnerLocationIsStale)
        #expect(row.viewerSharingEnabled && row.partnerSharingEnabled)
        #expect(row.viewerPausedUntil == now.addingTimeInterval(900))
        #expect(partners.filter { $0.snapshot.partnerLocation != nil }.count == 2)
        let rows = try read.fetch(FetchDescriptor<LocalAccessSyncSnapshot>())
        let mine = try #require(rows.first { $0.ownerUserID == owner })
        try verifyNamesRemoved(mine)
        let theirs = try #require(rows.first { $0.ownerUserID == other })
        #expect(try fields(theirs.relationshipStateData)["partner_nickname"] == "Nickname")
        #expect(try fields(theirs.restoreRequestData)["partner_name"] == "Earlier")
    }

    @Test func unrelatedRelationshipSurvivesAndUnpairedRestoreLosesOnlyItsName() throws {
        let context = try ModelContext(store())
        let state = try access(owner, couple)
        context.insert(state)
        context.insert(own(owner, couple))
        try context.save()
        try ArchiveProjectionReset.redact(owner: owner, couple: nil, in: context)
        #expect(try fields(state.restoreRequestData) == ["invite_id": "invite"])
        try ArchiveProjectionReset.redact(owner: owner, couple: UUID(), in: context)
        try context.save()
        #expect(try fields(state.relationshipStateData)["partner_nickname"] == "Nickname")
        #expect(try context.fetchCount(FetchDescriptor<LocalOwnLocationSnapshot>()) == 1)
    }

    @Test(arguments: SyncPendingOperationStatus.allCases)
    func onlyUnsentFixesSurvive(_ status: SyncPendingOperationStatus) throws {
        let container = try store()
        let context = ModelContext(container)
        let operation = try send(owner, couple)
        operation.status = status
        let reference = operation.requestData
        let fix = own(owner, couple, pending: operation.clientOperationID)
        let original = fix.snapshot
        context.insert(operation)
        context.insert(fix)
        try context.save()
        try ArchiveProjectionReset.redact(owner: owner, couple: couple, in: context)
        try context.save()
        let read = ModelContext(container)
        let snapshots = try read.fetch(FetchDescriptor<LocalOwnLocationSnapshot>()).map(\.snapshot)
        let finished = status == .succeeded || status == .failedTerminal || status == .unconfirmed
        #expect(snapshots == (finished ? [] : [original]))
        let retained = try #require(read.fetch(FetchDescriptor<LocalPendingSyncOperation>()).first)
        #expect(retained.status == status)
        #expect(retained.requestData == (finished ? nil : reference))
    }

    @Test func pendingLegacyUploadKeepsItsReferenceAndCanonicalFixWithinScope() throws {
        let container = try store()
        let context = ModelContext(container)
        let mine = try legacySend(owner, couple)
        let unrelated = try legacySend(owner, UUID())
        let other = try legacySend(UUID(), couple)
        let original = [unrelated.requestData, other.requestData]
        for item in [mine, unrelated, other] { context.insert(item) }
        context.insert(own(owner, couple, pending: mine.clientOperationID))
        try context.save()
        try ArchiveProjectionReset.redact(owner: owner, couple: couple, in: context)
        try context.save()
        #expect(try fields(mine.requestData) == ["coupleID": couple.uuidString])
        #expect(mine.requestHash == nil && mine.status == .queued)
        #expect([unrelated.requestData, other.requestData] == original)
        let read = ModelContext(container)
        let saved = try read.fetch(FetchDescriptor<LocalOwnLocationSnapshot>()).first
        #expect(saved?.pendingOperationID == mine.clientOperationID && saved?.latitude == 11)
    }

    enum Mismatch: CaseIterable {
        case owner, couple, operation, kind, reference, status
    }

    @Test(arguments: Mismatch.allCases)
    func danglingFixNeverBecomesPendingWork(_ mismatch: Mismatch) throws {
        let container = try store()
        let context = ModelContext(container)
        let operation = try send(owner, couple)
        var id = operation.clientOperationID
        switch mismatch {
        case .owner: operation.ownerUserID = UUID()
        case .couple: operation.requestData = try JSONEncoder().encode(LatestLocationReference(coupleID: UUID()))
        case .operation: id = UUID()
        case .kind: operation.operationKind = .updateLocationSharingPreference
        case .reference: operation.requestData = Data([0])
        case .status: operation.statusRawValue = "unknown"
        }
        context.insert(operation)
        context.insert(own(owner, couple, pending: id))
        try context.save()
        try ArchiveProjectionReset.redact(owner: owner, couple: couple, in: context)
        try context.save()
        let read = ModelContext(container)
        #expect(try read.fetchCount(FetchDescriptor<LocalOwnLocationSnapshot>()) == 0)
        #expect(try read.fetchCount(FetchDescriptor<LocalPendingSyncOperation>()) == 1)
    }

    private func store(_ configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)) throws
        -> ModelContainer {
        try ModelContainer(
            for: LocalOwnLocationSnapshot.self, LocalLocationVisibilitySnapshot.self,
            LocalPendingSyncOperation.self, LocalAccessSyncSnapshot.self,
            configurations: configuration
        )
    }

    private func own(_ user: UUID, _ pair: UUID, pending: UUID? = nil) -> LocalOwnLocationSnapshot {
        LocalOwnLocationSnapshot(snapshot: OwnLocationSnapshot(
            ownerUserID: user, coupleID: pair,
            location: LocationPoint(latitude: 11, longitude: 12, capturedAt: now),
            source: .manualRefresh, pendingOperationID: pending, updatedAt: now
        ))
    }

    private func partner(_ user: UUID, _ pair: UUID) -> LocalLocationVisibilitySnapshot {
        LocalLocationVisibilitySnapshot(snapshot: LocationVisibilitySnapshot(
            ownerUserID: user, coupleID: pair, viewerUserID: user, partnerUserID: UUID(),
            visibilityState: .viewerPaused, viewerSharingEnabled: true, partnerSharingEnabled: true,
            partnerLocation: LocationPoint(
                latitude: 31, longitude: 32, accuracyMeters: 33, capturedAt: now, updatedAt: now
            ),
            partnerLocationIsStale: true, updatedAt: now, refreshedAt: now,
            viewerPausedUntil: now.addingTimeInterval(900)
        ))
    }

    private func send(_ user: UUID, _ pair: UUID) throws -> LocalPendingSyncOperation {
        LocalPendingSyncOperation(
            ownerUserID: user, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
            operationKind: .updateLatestPartnerLocation, idempotencyScope: "location",
            requestData: try JSONEncoder().encode(LatestLocationReference(coupleID: pair))
        )
    }

    private func legacySend(_ user: UUID, _ pair: UUID) throws -> LocalPendingSyncOperation {
        let item = try send(user, pair)
        item.requestData = try JSONSerialization.data(withJSONObject: [
            "coupleID": pair.uuidString, "latitude": 43.000229879235, "longitude": 12,
        ])
        item.requestHash = Data("legacy-hash".utf8)
        return item
    }

    private func access(_ user: UUID, _ pair: UUID) throws -> LocalAccessSyncSnapshot {
        let row = LocalAccessSyncSnapshot(
            ownerUserID: user, userEntitlementData: Data([1]), coupleEntitlementData: Data([2]),
            relationshipStateData: try JSONEncoder().encode([
                "couple_id": pair.uuidString, "partner_account_name": "Name", "partner_nickname": "Nickname",
                "relationship_status": "active", "future": "archive-test-metadata",
            ])
        )
        row.restoreRequestData = try JSONEncoder().encode(["partner_name": "Earlier", "invite_id": "invite"])
        return row
    }

    private func verifyNamesRemoved(_ row: LocalAccessSyncSnapshot) throws {
        #expect(row.userEntitlementData == Data([1]) && row.coupleEntitlementData == Data([2]))
        #expect(try fields(row.relationshipStateData) == [
            "couple_id": couple.uuidString, "relationship_status": "active", "future": "archive-test-metadata",
        ])
        #expect(try fields(row.restoreRequestData) == ["invite_id": "invite"])
    }

    private func fields(_ data: Data?) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: #require(data))
    }
}

extension ArchiveProjectionResetTests {
    @Test(arguments: [false, true])
    func onlyPersonalLossRetiresPendingLocationGrantsAndFixes(_ lostArchive: Bool) throws {
        let container = try store()
        let context = ModelContext(container)
        let enabled = try choice(owner, couple, enabled: true)
        let pause = try choice(owner, couple, enabled: true, paused: true)
        pause.status = .sending
        let withdrawal = try choice(owner, couple, enabled: false)
        let differentPair = try choice(owner, UUID(), enabled: true)
        let differentOwner = try choice(UUID(), couple, enabled: true)
        let draft = try send(owner, couple)
        draft.operationKind = .sendThreadMessage
        let upload = try legacySend(owner, couple)
        upload.status = .failedRetryable
        let keep = [withdrawal, differentPair, differentOwner, draft]
        let other = [enabled, pause, upload]
        let expected = Dictionary(uniqueKeysWithValues: keep.map { ($0.clientOperationID, $0.requestData) })
        let keptIDs = Set((lostArchive ? keep : keep + other).map(\.clientOperationID))
        for operation in keep + other { context.insert(operation) }
        context.insert(own(owner, couple, pending: upload.clientOperationID))
        context.insert(partner(owner, couple))
        try context.save()
        for _ in 0..<2 {
            try ArchiveProjectionReset.redact(owner: owner, couple: couple, lostArchive: lostArchive, in: context)
            try context.save()
        }

        let read = ModelContext(container)
        let remaining = try read.fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(Set(remaining.map(\.clientOperationID)) == keptIDs)
        for operation in remaining {
            if let original = expected[operation.clientOperationID] { #expect(operation.requestData == original) }
        }
        let row = try #require(read.fetch(FetchDescriptor<LocalLocationVisibilitySnapshot>()).first)
        #expect(row.viewerSharingEnabled != lostArchive)
        #expect(row.partnerSharingEnabled && row.snapshot.partnerLocation == nil)
        #expect(row.snapshot.visibilityState == (lostArchive ? .disabled : .viewerPaused))
        #expect((row.viewerPausedUntil == nil) == lostArchive)
        let count = try read.fetchCount(FetchDescriptor<LocalOwnLocationSnapshot>())
        #expect(count == (lostArchive ? 0 : 1))
    }

    private func choice(
        _ user: UUID, _ pair: UUID, enabled: Bool, paused: Bool = false
    ) throws -> LocalPendingSyncOperation {
        let payload = LocationSharingOperationPayload(
            coupleID: pair, isEnabled: enabled, consentVersion: enabled ? "location-sharing-v4" : nil,
            source: .settingsToggle, pausedUntil: paused ? now.addingTimeInterval(900) : nil
        )
        return LocalPendingSyncOperation(
            ownerUserID: user,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: .distantFuture),
            operationKind: .updateLocationSharingPreference, idempotencyScope: "location-preference",
            requestData: try JSONEncoder().encode(payload)
        )
    }
}
