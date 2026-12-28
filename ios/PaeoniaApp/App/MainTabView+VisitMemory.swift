import SwiftUI

extension MainTabView {
    /// After a save from the Us tab's visit photo card: the memory's screen in the Memories tab, the
    /// way the look-back card opens a memory, where it celebrates once (`MemoryCelebration`).
    func openSavedVisitMemory(_ memoryID: UUID) {
        memoriesViewModel.celebrationRequestedMemoryID = memoryID
        selection.wrappedValue = .memories
        memoriesPath = [MemoriesDestination(memoryID: memoryID)]
    }

    /// After a save in the Memories tab's own form, which still covers the timeline. No animation, so
    /// the form slides away from the memory itself. Returns whether it opened.
    func openSavedMemory(_ memoryID: UUID) -> Bool {
        guard selection.wrappedValue == .memories, memoriesPath.isEmpty else { return false }
        var atOnce = Transaction()
        atOnce.disablesAnimations = true
        withTransaction(atOnce) { memoriesPath = [MemoriesDestination(memoryID: memoryID)] }
        return true
    }
}
