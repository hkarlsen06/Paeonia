import SwiftUI
import UIKit

/// A memory that was just saved from "Send to", and its pictures for the moment it opens with.
struct ArrivingMemory {
    let record: MemoryRecord
    /// Nil when no moment plays.
    let photos: [UIImage]?

    init?(_ record: MemoryRecord?, photos: [UIImage]?) {
        guard let record else { return nil }
        self.record = record
        self.photos = photos
    }
}

/// A picture that goes to Memories and nowhere else opens as a memory, on top of the camera and with its moment
/// (`MemoryMoment`). Closing the memory leads back to the camera.
extension CameraTabModel {
    private var moment: MemoryMoment? { sending?.memories.moment }

    /// Memories is the only place ticked, so what the next moment needs is made ready before Send.
    func prepareMoment(for choice: CameraSendChoice) async {
        if choice.opensMemory { _ = await moment?.prepare([]) }
    }

    /// Runs beside the save, which never waits for it.
    func momentPhotos(of media: StoryPostMedia, for choice: CameraSendChoice) async -> [UIImage]? {
        guard choice.opensMemory else { return nil }
        let content: MemoryDraftMedia.Content = switch media {
        case let .photo(data): .photo(data)
        case let .video(video): .video(video)
        }
        return await moment?.prepare([MemoryDraftMedia(content: content)])
    }

    /// Sends what is in the editor and closes "Send to". A memory that went nowhere else opens under it first. False
    /// when it couldn't be sent, and then everything stays as it is.
    func send(_ sendTo: CameraSendTo) async -> Bool {
        guard await sendTo.editor.share(to: sendTo.destination) else { return false }
        let close = {
            self.sendTo = nil
            // The queue holds the photo or video now, so the live camera comes back.
            sendTo.editor.discard()
            self.posted()
        }
        let arriving = arriving
        self.arriving = nil
        // The person can have left the app or the tab while it saved. A link closes "Send to" before it leaves the tab.
        guard let arriving, let moment, isInFront, self.sendTo != nil, session?.isCurrent == true else {
            close()
            return true
        }
        MemoryMoment.settle {
            sendTo.destination.hasSent = true
            sendTo.editor.waitForMemory()
        }
        moment.play(arriving.record, photos: arriving.photos, open: {
            open([MemoriesDestination(memoryID: arriving.record.snapshot.memoryID)])
            return true
        }, close: close)
        return true
    }

    /// For someone who asks for the camera while a memory is open on it. A sheet over the memory can hold words the
    /// person wrote, so then it stays.
    func showCamera() {
        if !path.isEmpty, !PaeoniaAppWindow.isCovered { open([]) }
    }

    private func open(_ path: [MemoriesDestination]) {
        var atOnce = Transaction()
        atOnce.disablesAnimations = true
        withTransaction(atOnce) { self.path = path }
    }
}
