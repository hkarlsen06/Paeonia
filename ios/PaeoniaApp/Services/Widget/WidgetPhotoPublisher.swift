import Foundation

/// Refresh the photo widget on an app wake, a live change and a paired launch.
/// WidgetKit has no relationship keys and can read only the resulting previews.
actor WidgetPhotoPublisher {
    static let shared = WidgetPhotoPublisher()

    private var generation: UInt64 = 0

    func refresh(ownerUserID: UUID?, from snapshot: RemoteWidgetPhotos? = nil) async {
        guard let ownerUserID, let container = PaeoniaAppGroup.containerURL,
              let client = try? PaeoniaConvexClientProvider.shared.client(),
              let identity = try? client.encryption.requireIdentity(), identity.userID == ownerUserID,
              identity.coupleID != nil, identity.partnerID != nil else { return }
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: ownerUserID)
        generation &+= 1
        let ticket = generation
        do {
            let current = try await currentPhotos(snapshot, client: client)
            guard ticket == generation, !Task.isCancelled else { return }
            if let photo = current.fromPartner {
                if WidgetPhotoProjection.isShowing(photo.mediaAssetID, in: container) { return }
                let context = MediaReadContext(.widgetPhoto, authorID: identity.partnerID)
                guard let link = try await client.authorizedMedia(
                    for: photo.mediaAssetID, use: .attachment(context)
                ) else {
                    try commit(nil, in: container, identity: identity, token: token, ticket: ticket)
                    return
                }
                let bytes = try await link.download(timeout: 12)
                guard ticket == generation, !Task.isCancelled else { return }
                let projection = try WidgetPhotoProjection(
                    bytes: bytes, assetID: photo.mediaAssetID, sentAt: photo.sentAt
                )
                try commit(projection, in: container, identity: identity, token: token, ticket: ticket)
            } else {
                try commit(nil, in: container, identity: identity, token: token, ticket: ticket)
            }
        } catch PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode?, message: _) {
            try? commit(nil, in: container, identity: identity, token: token, ticket: ticket)
        } catch {
            // A transient failure leaves the last authenticated projection until the next refresh.
        }
    }

    private func currentPhotos(
        _ snapshot: RemoteWidgetPhotos?, client: PaeoniaConvexClient
    ) async throws -> RemoteWidgetPhotos {
        if let snapshot { return snapshot }
        return try await LiveWidgetPhotoGateway(client: client).photos()
    }

    private func commit(
        _ photo: WidgetPhotoProjection?, in container: URL, identity: EncryptionIdentity,
        token: LocalPrivacyWriteGuard.Token, ticket: UInt64
    ) throws {
        guard generation == ticket, !Task.isCancelled else { return }
        let changed = try LocalPrivacyWriteGuard.shared.write(ownerUserID: identity.userID, token: token) {
            guard WidgetSyncIdentityStore.shared.load().currentUserID == identity.userID else { return false }
            if let photo {
                return try WidgetPayloadFileLock.withExclusiveAccess(in: container) {
                    guard try PaeoniaEncryption.shared.requireIdentity() == identity else { return false }
                    try photo.publish(in: container)
                    return true
                }
            }
            // A busy lock must not keep a withdrawn photo on the widget.
            return try WidgetPayloadFileLock.removing(in: container) {
                guard try PaeoniaEncryption.shared.requireIdentity() == identity else { return false }
                let url = container.appending(path: WidgetPhotoFiles.payloadPath)
                let existed = FileManager.default.fileExists(atPath: url.path)
                WidgetPhotoProjection.remove(in: container)
                return existed
            }
        }
        if changed { WidgetPhotoWidgetReloader.reload() }
    }
}
