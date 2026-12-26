import Foundation
import Observation

/// The saved state of Home's "Things to try together" card for the current couple, and
/// whether this person has saved a memory. `MainTabView` builds the card from this and
/// from the other tabs' view models (`MainTabView+FirstSteps.swift`).
///
/// The Memories tab reads its list only when it opens, so this reads the memories on the
/// phone itself, and only while the card still waits for a memory.
@Observable
final class HomeFirstStepsModel {
    /// Nil while there is no couple, or its first day sequence has not finished on this phone.
    private(set) var progress: HomeFirstStepsProgress?
    /// The first day was over before the app opened, so the card shows what this phone remembers of
    /// it from the first frame. The rows done since then tick once they load.
    private(set) var isRemembered = false
    /// This person saved a memory that is on this phone. Nil until read.
    private(set) var hasOwnMemory: Bool?
    /// The memories on this phone could not be read.
    private(set) var ownMemoryReadFailed = false
    private(set) var deferredGiftRevisionID: UUID?

    @ObservationIgnored private let store: any PairingCelebrationStoring
    @ObservationIgnored private let memoryService: any MemoryDataServicing
    @ObservationIgnored private var coupleID: UUID?

    init(store: any PairingCelebrationStoring, memoryService: any MemoryDataServicing) {
        self.store = store
        self.memoryService = memoryService
    }

    /// Reads the saved card and gift reminder before Us first shows, so they don't come in later and
    /// push down what is under them.
    func remember(coupleID: UUID?) {
        isRemembered = false
        guard let coupleID, let day = store.postPairingProgress(forCoupleID: coupleID), day.isFinished else { return }
        self.coupleID = coupleID
        progress = store.homeFirstSteps(forCoupleID: coupleID)
        deferredGiftRevisionID = day.deferredGiftRevisionID
        isRemembered = true
    }

    /// Reads the couple's saved card, then follows this person's memories until one is saved.
    /// Runs until the calling task is cancelled. The first day has to be over, or about to end
    /// with the celebration Us is built behind (`UsArrival`).
    func load(coupleID: UUID?, ownerUserID: UUID?, firstDayIsEnding: Bool = false) async {
        self.coupleID = coupleID
        progress = nil
        hasOwnMemory = nil
        ownMemoryReadFailed = false
        deferredGiftRevisionID = nil
        guard let coupleID else { return }
        let day = store.postPairingProgress(forCoupleID: coupleID)
        guard firstDayIsEnding || day?.isFinished == true else { return }
        deferredGiftRevisionID = day?.deferredGiftRevisionID
        let saved = store.homeFirstSteps(forCoupleID: coupleID)
        progress = saved
        guard !saved.isClosed, !saved.doneSteps.contains(.memory), let ownerUserID else { return }

        // Subscribed before the first read, so a memory saved while it runs still arrives.
        let changes = LocalStoreChanges.changes(in: .memories)
        await readOwnMemory(ownerUserID: ownerUserID)
        for await change in changes {
            guard !Task.isCancelled, hasOwnMemory != true else { return }
            guard change.ownerUserID == nil || change.ownerUserID == ownerUserID else { continue }
            await readOwnMemory(ownerUserID: ownerUserID)
        }
    }

    /// The gift remains in drawing history when the reminder is dismissed.
    func clearGiftReminder(sentDrawing: Bool) {
        guard let coupleID, let deferredGiftRevisionID, var day = store.postPairingProgress(forCoupleID: coupleID),
              day.deferredGiftRevisionID == deferredGiftRevisionID else { return }
        day.deferredGiftRevisionID = nil
        if sentDrawing { day.drewBack = true }
        store.savePostPairingProgress(day, forCoupleID: coupleID)
        self.deferredGiftRevisionID = nil
    }

    /// Ticks the rows seen done, for good.
    func record(_ doneSteps: Set<HomeFirstStep>) {
        guard let coupleID, var progress, !doneSteps.isSubset(of: progress.doneSteps) else { return }
        progress.doneSteps.formUnion(doneSteps)
        save(progress, coupleID: coupleID)
    }

    func close() {
        guard let coupleID, var progress else { return }
        progress.isClosed = true
        save(progress, coupleID: coupleID)
    }

    func undoClose(for id: UUID) {
        guard coupleID == id, var progress, progress.isClosed else { return }
        progress.isClosed = false
        save(progress, coupleID: id)
    }

    private func save(_ progress: HomeFirstStepsProgress, coupleID: UUID) {
        self.progress = progress
        store.saveHomeFirstSteps(progress, forCoupleID: coupleID)
    }

    private func readOwnMemory(ownerUserID: UUID) async {
        let records = (try? await memoryService.loadCachedMemories(ownerUserID: ownerUserID, includeHidden: false))
        guard !Task.isCancelled else { return }
        ownMemoryReadFailed = records == nil
        guard let records else { return }
        hasOwnMemory = records.contains { $0.snapshot.createdByUserID == ownerUserID }
    }
}
