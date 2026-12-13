import Foundation
import Observation
import UIKit

/// The photo screen: the photo on the partner's widget, which this person can change or take
/// off, and the one the partner put on theirs. A chosen photo waits on screen for Send, and
/// stays there with a retry when the send fails.
@Observable
final class WidgetPhotoViewModel {
    /// A photo the person chose and has not sent yet.
    struct Choice: Equatable {
        let photo: CleanPhoto
        let image: UIImage
        /// Kept across retries, so a send that reached the server is not made twice.
        let attempt: WidgetPhotoSendAttempt
    }

    enum Activity: Equatable {
        case idle
        case preparing
        case sending
        case removing
    }

    /// Nil until the cache or the server answered.
    private(set) var photos: RemoteWidgetPhotos?
    /// Why the first load failed, while nothing is cached.
    private(set) var loadFailure: PaeoniaFailure?
    private(set) var choice: Choice?
    private(set) var activity = Activity.idle
    /// Why the last send failed. The choice stays on screen.
    private(set) var sendFailure: PaeoniaFailure?
    /// Why the last removal failed.
    private(set) var removeFailure: PaeoniaFailure?
    /// The picked file could not be read as a photo.
    private(set) var choiceUnreadable = false
    /// Photos this phone sent on this visit, so they show at once without a download.
    private(set) var sentImages: [UUID: UIImage] = [:]

    private let ownerUserID: UUID?
    private let coupleID: UUID?
    private let gateway: (any WidgetPhotoGatewaying)?
    private let cache: any WidgetPhotoCaching
    private let operations: any SyncClientOperationProviding

    init(
        ownerUserID: UUID?,
        coupleID: UUID?,
        gateway: (any WidgetPhotoGatewaying)? = WidgetPhotoGatewayFactory.makeDefault(),
        cache: any WidgetPhotoCaching = FileWidgetPhotoCache.shared,
        operations: any SyncClientOperationProviding = SyncClientOperationFactory.shared
    ) {
        self.ownerUserID = ownerUserID
        self.coupleID = coupleID
        self.gateway = gateway
        self.cache = cache
        self.operations = operations
    }

    var isBusy: Bool { activity != .idle }

    /// Reads the cache, asks the server, then re-reads whenever the live feed writes.
    func run() async {
        await readCache()
        await refresh()
        guard let ownerUserID else { return }
        for await change in LocalStoreChanges.changes(in: .widgetPhoto) where change.ownerUserID == ownerUserID {
            await readCache()
        }
    }

    func refresh() async {
        guard let gateway else {
            if photos == nil { loadFailure = .other }
            return
        }
        do {
            let ticket = await cache.beginFetch()
            let fresh = try await gateway.photos()
            loadFailure = nil
            if let ownerUserID, await !cache.saveFetched(fresh, ownerUserID: ownerUserID, ticket: ticket) {
                await readCache()
            } else {
                photos = fresh
            }
        } catch {
            if photos == nil, !error.isCancellation { loadFailure = PaeoniaFailure(error) }
        }
    }

    private func readCache() async {
        guard let ownerUserID, let cached = await cache.photos(ownerUserID: ownerUserID) else { return }
        photos = cached
    }

    /// The picker may need to download the photo. Reserve the preview before that
    /// read so a late result cannot replace another choice or interrupt a send.
    func choose(_ read: () async -> Data?) async {
        guard !isBusy, choice == nil, !Task.isCancelled else { return }
        activity = .preparing
        sendFailure = nil
        choiceUnreadable = false
        defer { activity = .idle }
        guard let data = await read(), !Task.isCancelled,
              let photo = await CleanPhotoJPEG.makeAsync(from: data), !Task.isCancelled,
              let image = UIImage(data: photo.jpeg) else {
            choiceUnreadable = !Task.isCancelled
            return
        }
        choice = Choice(photo: photo, image: image, attempt: WidgetPhotoSendAttempt.make(operations: operations))
    }

    func cancelChoice() {
        guard !isBusy else { return }
        choice = nil
        sendFailure = nil
    }

    /// Sends the chosen photo. A failure keeps it on screen, and sending again retries the same send.
    func send() async {
        guard let choice, let gateway, let coupleID, !isBusy else { return }
        activity = .sending
        sendFailure = nil
        defer { activity = .idle }
        do {
            let assetID = try await gateway.send(choice.photo, coupleID: coupleID, attempt: choice.attempt)
            sentImages[assetID] = choice.image
            self.choice = nil
            await refresh()
        } catch {
            sendFailure = PaeoniaFailure(error)
        }
    }

    /// Takes this person's photo off the partner's widget.
    func remove() async {
        guard let gateway, !isBusy else { return }
        activity = .removing
        removeFailure = nil
        defer { activity = .idle }
        do {
            try await gateway.remove(operation: operations.makeOperation())
            photos?.fromMe = nil
            await refresh()
        } catch {
            removeFailure = PaeoniaFailure(error)
        }
    }
}
