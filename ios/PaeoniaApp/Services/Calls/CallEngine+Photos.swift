import UIKit

/// Photos of the partner's video during a call. `docs/calling-plan.md` has the decisions.
extension CallEngine {
    /// How long the call says a photo was taken, or did not save.
    static let photoNoticeLinger: Duration = .seconds(4)

    func takePhoto() {
        guard let run, !run.isFinished, let session = center?.session, session.partnerCamera == .on else { return }
        switch session.phase {
        case .active, .reconnecting: break
        case .ringing, .connecting, .ended: return
        }
        guard let frame = partnerVideo.snapshot(), let keep = center?.keepPhoto else {
            photoNoticeChanged(.failed, in: run)
            return
        }
        run.media?.sendPhoto()
        let callID = run.callID
        Task { [weak self] in
            // The memory takes the photo even when the call ended meanwhile.
            guard let photo = await CallPhoto.make(from: frame), let memoryID = await keep(photo.jpeg, callID) else {
                self?.photoNoticeChanged(.failed, in: run)
                return
            }
            self?.photoNoticeChanged(.taken(id: UUID(), thumbnail: photo.thumbnail, memoryID: memoryID), in: run)
        }
    }

    func watchPhotos(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerPhoto = { [weak self, weak run] in
            guard let self, let run else { return }
            photoNoticeChanged(.partnerTook, in: run)
        }
    }

    /// Each notice replaces the one before and shows for `photoNoticeLinger`.
    func photoNoticeChanged(_ notice: CallPhotoNotice?, in run: CallRun) {
        guard run === self.run, !run.isFinished, let center, center.session != nil else { return }
        center.session?.photoNotice = notice
        run.photoNotice?.cancel()
        run.photoNotice = nil
        guard notice != nil else { return }
        run.photoNotice = Task { [weak self, weak run] in
            try? await Task.sleep(for: Self.photoNoticeLinger)
            guard !Task.isCancelled, let self, let run else { return }
            photoNoticeChanged(nil, in: run)
        }
    }
}

/// A photo of the partner's video: a JPEG for the memory and a small one for the notice.
nonisolated struct CallPhoto: Sendable {
    static let thumbnailSide: CGFloat = 160

    let jpeg: Data
    let thumbnail: Data

    /// Compressing takes a noticeable moment, so it runs off the main actor.
    @concurrent
    static func make(from frame: CGImage) async -> CallPhoto? {
        let image = UIImage(cgImage: frame)
        guard let jpeg = ImageCompressor.compress(image)?.data, let thumbnail = thumbnail(of: image) else {
            return nil
        }
        return CallPhoto(jpeg: jpeg, thumbnail: thumbnail)
    }

    static func thumbnail(of image: UIImage) -> Data? {
        let longerSide = max(image.size.width, image.size.height)
        guard longerSide > 0 else { return nil }
        let scale = min(1, thumbnailSide / longerSide)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return image.preparingThumbnail(of: size)?.jpegData(compressionQuality: 0.8)
    }
}
