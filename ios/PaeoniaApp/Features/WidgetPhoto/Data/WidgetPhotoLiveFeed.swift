import Foundation

/// Keeps the widget photos current while the Us tab is open. Each result of
/// `widgetPhotos:get_widget_photos` goes into the cache, then the photo screen and the Us tab
/// re-read. A new or removed photo from the partner reloads the photo widget too.
nonisolated struct WidgetPhotoLiveFeed: LiveFeed {
    /// The Us tab shows the photo row and opens the photo screen. A push reloads the widget otherwise.
    var activation: LiveFeedActivation {
        .whileNeeded([.usTab])
    }

    private let cache: any WidgetPhotoCaching

    init(cache: any WidgetPhotoCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        guard session.activeCoupleID != nil else {
            return
        }

        let results = live.subscribe("widgetPhotos:get_widget_photos", as: RemoteWidgetPhotos.self)
        for await result in results {
            guard !Task.isCancelled else {
                return
            }
            guard case let .value(photos) = result else {
                continue
            }
            let previous = await cache.photos(ownerUserID: session.userID)
            await cache.save(photos, ownerUserID: session.userID)
            // The write may have finished after a cancel. The coordinator waits for
            // this task before a privacy purge, so nothing is written after it.
            guard !Task.isCancelled else {
                return
            }
            if previous?.fromPartner?.mediaAssetID != photos.fromPartner?.mediaAssetID
                || previous?.fromPartner?.senderName != photos.fromPartner?.senderName {
                await WidgetPhotoPublisher.shared.refresh(ownerUserID: session.userID, from: photos)
            }
            LocalStoreChanges.post(.widgetPhoto, ownerUserID: session.userID)
        }
    }
}
