import Foundation

extension MemoriesViewModel {
    /// "Try again" under a memory with something the server refused.
    func sendAgain(_ memoryID: UUID) async {
        guard let permission = savePermission() else { return }
        await resendRefused(memoryID, permission)
        await load()
        syncInBackground()
    }

    /// Puts what the server refused on the memory back in line, as the person has it now. Returns false
    /// when it refused nothing, or when the phone could not save it.
    @discardableResult
    func resendRefused(_ memoryID: UUID, _ permission: MemorySavePermission) async -> Bool {
        guard notSentMemoryIDs.contains(memoryID) else { return false }
        return await perform("Sending a refused memory again failed", notice: .createFailed, memoryID: memoryID) {
            try await memoryService.sendAgain(
                ownerUserID: permission.userID, memoryID: memoryID, privacyToken: permission.token
            ) { [mediaPreparation] upload, ownerUserID in
                await mediaPreparation.cache(upload, ownerUserID: ownerUserID, token: permission.token)
            }
        }
    }
}
