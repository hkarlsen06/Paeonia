import Foundation

// Hiding the words of today's question on Us. All of it stays on this phone.
extension ThreadChatService {
    func hiddenExchange(ownerUserID: UUID) async -> UUID? {
        await cache.hiddenExchange(ownerUserID: ownerUserID)
    }

    func hideExchange(ownerUserID: UUID, instanceID: UUID) async {
        await cache.hideExchange(ownerUserID: ownerUserID, instanceID: instanceID)
    }

    func showExchange(ownerUserID: UUID, instanceID: UUID) async {
        await cache.showExchange(ownerUserID: ownerUserID, instanceID: instanceID)
    }

    func hidingTipExchange(ownerUserID: UUID) async -> UUID? {
        await cache.hidingTipExchange(ownerUserID: ownerUserID)
    }

    func saveHidingTip(ownerUserID: UUID, instanceID: UUID) async {
        await cache.saveHidingTip(ownerUserID: ownerUserID, instanceID: instanceID)
    }
}
