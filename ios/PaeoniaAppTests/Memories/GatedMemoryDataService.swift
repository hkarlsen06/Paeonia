import Foundation
@testable import PaeoniaApp

// The forwarding methods mirror `MemoryDataServicing`, including its parameter counts.
// swiftlint:disable function_parameter_count

/// Forwards to a real data service, but can hold cached reads after they have read the
/// store, so a test can choose which one finishes first.
actor GatedMemoryDataService {
    private let base: MemoryDataService
    private var shouldHoldNextLoad = false
    private var failsReads = false
    private var failingRemovalCall: Int?
    private var failsNextAttach = false
    private var removalCalls = 0
    /// The oldest first.
    private var heldLoads: [CheckedContinuation<Void, Never>] = []
    private var beforeNextNoteWrite: (@Sendable () async throws -> Void)?

    init(base: MemoryDataService) {
        self.base = base
    }

    func setReadFailure(_ shouldFail: Bool) {
        failsReads = shouldFail
    }

    func failRemoval(call: Int) {
        failingRemovalCall = call
    }

    /// The next photo attach fails to save on this phone.
    func failNextAttach() {
        failsNextAttach = true
    }

    /// Runs `hook` when the next note write starts, after the caller read the memory.
    func runBeforeNextNoteWrite(_ hook: @escaping @Sendable () async throws -> Void) {
        beforeNextNoteWrite = hook
    }

    func holdNextLoad() {
        shouldHoldNextLoad = true
    }

    func waitUntilHolding(_ count: Int = 1) async {
        while heldLoads.count < count {
            await Task.yield()
        }
    }

    /// Lets the oldest held read go on.
    func release() {
        guard !heldLoads.isEmpty else { return }
        heldLoads.removeFirst().resume()
    }

    func repairQueuedCacheWrite(_ record: MemoryRecord) async throws {
        try await base.repairQueuedCacheWrite(record)
    }

    func loadCachedMemories(ownerUserID: UUID, includeHidden: Bool) async throws -> [MemoryRecord] {
        if failsReads { throw CocoaError(.fileReadUnknown) }
        let records = try await base.loadCachedMemories(ownerUserID: ownerUserID, includeHidden: includeHidden)
        if shouldHoldNextLoad {
            shouldHoldNextLoad = false
            await withCheckedContinuation { heldLoads.append($0) }
        }
        return records
    }

    func loadCachedMemory(ownerUserID: UUID, memoryID: UUID) async throws -> MemoryRecord? {
        if failsReads { throw CocoaError(.fileReadUnknown) }
        return try await base.loadCachedMemory(ownerUserID: ownerUserID, memoryID: memoryID)
    }

    func createMemory(
        ownerUserID: UUID,
        coupleID: UUID,
        memoryID: UUID,
        title: String,
        memoryDate: String,
        noteBody: String?,
        optimisticMedia: [MemoryMediaSnapshot],
        uploads: [MemoryQueuedUpload],
        place: MemoryPlace?,
        visitID: UUID?,
        callID: UUID?,
        operation: SyncClientOperation,
        privacyToken: LocalPrivacyWriteGuard.Token?
    ) async throws -> MemoryRecord {
        try await base.createMemory(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            memoryID: memoryID,
            title: title,
            memoryDate: memoryDate,
            noteBody: noteBody,
            optimisticMedia: optimisticMedia,
            uploads: uploads,
            place: place,
            visitID: visitID,
            callID: callID,
            operation: operation,
            privacyToken: privacyToken
        )
    }

    func setMemoryPlace(
        ownerUserID: UUID,
        memoryID: UUID,
        place: MemoryPlace?,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        try await base.setMemoryPlace(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            place: place,
            operation: operation
        )
    }

    func updateMemory(
        ownerUserID: UUID,
        memoryID: UUID,
        expectedRevision: Int,
        title: String,
        memoryDate: String,
        photoDescriptions: [MemoryPhotoDescription] = [],
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        try await base.updateMemory(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            expectedRevision: expectedRevision,
            title: title,
            memoryDate: memoryDate,
            photoDescriptions: photoDescriptions,
            operation: operation
        )
    }

    func hideMemory(
        ownerUserID: UUID,
        memoryID: UUID,
        expectedRevision: Int,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        try await base.hideMemory(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            expectedRevision: expectedRevision,
            operation: operation
        )
    }

    func upsertMemoryNote(
        ownerUserID: UUID,
        memoryID: UUID,
        expectedRevision: Int?,
        body: String,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        if let hook = beforeNextNoteWrite {
            beforeNextNoteWrite = nil
            try await hook()
        }
        return try await base.upsertMemoryNote(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            expectedRevision: expectedRevision,
            body: body,
            operation: operation
        )
    }

    func attachMemoryMedia(
        ownerUserID: UUID,
        memoryID: UUID,
        optimisticMedia: [MemoryMediaSnapshot],
        uploads: [MemoryQueuedUpload],
        callID: UUID?,
        operation: SyncClientOperation,
        privacyToken: LocalPrivacyWriteGuard.Token?
    ) async throws -> MemoryRecord {
        if failsNextAttach {
            failsNextAttach = false
            throw CocoaError(.fileWriteUnknown)
        }
        return try await base.attachMemoryMedia(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            optimisticMedia: optimisticMedia,
            uploads: uploads,
            callID: callID,
            operation: operation,
            privacyToken: privacyToken
        )
    }

    func removeMemoryMedia(
        ownerUserID: UUID,
        memoryID: UUID,
        memoryMediaID: UUID,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        removalCalls += 1
        if removalCalls == failingRemovalCall { throw CocoaError(.fileWriteUnknown) }
        return try await base.removeMemoryMedia(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            memoryMediaID: memoryMediaID,
            operation: operation
        )
    }

    func deleteOwnNote(ownerUserID: UUID, memoryID: UUID, operation: SyncClientOperation) async throws
        -> MemoryRecord {
        try await base.deleteOwnNote(ownerUserID: ownerUserID, memoryID: memoryID, operation: operation)
    }

    func memoriesNotSent(ownerUserID: UUID) async throws -> Set<UUID> {
        try await base.memoriesNotSent(ownerUserID: ownerUserID)
    }

    func sendAgain(
        ownerUserID: UUID, memoryID: UUID, privacyToken: LocalPrivacyWriteGuard.Token
    ) async throws {
        try await base.sendAgain(ownerUserID: ownerUserID, memoryID: memoryID, privacyToken: privacyToken)
    }
}

extension GatedMemoryDataService: MemoryDataServicing {}
// swiftlint:enable function_parameter_count
