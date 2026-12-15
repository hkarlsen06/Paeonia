import Foundation

/// A directory event can remove access immediately. It never approves a device.
extension EncryptionDirectory {
    @MainActor
    func observeWidgets(identity: EncryptionIdentity?) {
        #if os(iOS)
        if let container = PaeoniaAppGroup.containerURL {
            try? WidgetProjectionApproval.read(in: container).observe(
                owner: account.userID, session: identity,
                membership: (coupleID, partner?.userID), in: container
            ) { archive, device in
                guard let record = account.accounts.first(where: { $0.archiveID == archive }) else {
                    return nil
                }
                guard record.supersededAt == nil else { return false }
                guard let entry = account.devices.first(where: { $0.id == device }) else { return nil }
                return entry.archiveID == archive && entry.revokedAt == nil
            }
        }
        #endif
    }

    func mustLock(_ current: EncryptionIdentity) -> Bool {
        if !account.devices.contains(where: { $0.id == current.deviceID && $0.revokedAt == nil }) {
            return true
        }
        guard let active = current.epochID else { return false }
        return current.coupleID != coupleID || current.partnerID != partner?.userID ||
            !epochs.contains { $0.id == active && $0.endedAt == nil && $0.acceptance != nil }
    }
}

extension EncryptionAction {
    var isRefresh: Bool {
        if case .refresh = self { return true }
        return false
    }
}
