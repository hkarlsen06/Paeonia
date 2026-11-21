import UIKit

/// Photos of the call, of the partner's video with this person's camera in a corner.
/// `docs/calling-plan.md` has the decisions.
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
        // The person taking the photo is in it too, as they see themselves on the call screen.
        let own = session.isCameraOn ? localVideo.snapshot() : nil
        run.media?.sendPhoto()
        center?.session?.photoFlashes += 1
        let callID = run.callID
        Task { [weak self] in
            // The memory takes the photo even when the call ended meanwhile.
            guard let photo = await CallPhoto.make(partner: frame, own: own),
                  let memoryID = await keep(photo.jpeg, callID) else {
                self?.photoNoticeChanged(.failed, in: run)
                return
            }
            self?.photoNoticeChanged(.taken(id: UUID(), thumbnail: photo.thumbnail, memoryID: memoryID), in: run)
        }
    }

    func watchPhotos(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerPhoto = { [weak self, weak run] in
            guard let self, let run, run === self.run, !run.isFinished else { return }
            center?.session?.photoFlashes += 1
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

/// A photo of the call: the partner's video, with this person's camera in a corner when it is on.
/// A JPEG for the memory and a small one for the notice.
nonisolated struct CallPhoto: Sendable {
    static let thumbnailSide: CGFloat = 160
    /// The corner picture's width as a share of the photo's shorter side, its margin, and its
    /// corner radius, close to the preview on the call screen.
    static let insetShare: CGFloat = 0.3
    static let insetMarginShare: CGFloat = 0.04
    static let insetCornerShare: CGFloat = 0.12

    let jpeg: Data
    let thumbnail: Data

    /// Compressing takes a noticeable moment, so it runs off the main actor.
    @concurrent
    static func make(partner: CGImage, own: CGImage?) async -> CallPhoto? {
        let image = own.map { compose(partner: partner, own: $0) } ?? UIImage(cgImage: partner)
        guard let jpeg = ImageCompressor.compress(image)?.data, let thumbnail = thumbnail(of: image) else {
            return nil
        }
        return CallPhoto(jpeg: jpeg, thumbnail: thumbnail)
    }

    static func compose(partner: CGImage, own: CGImage) -> UIImage {
        let size = CGSize(width: partner.width, height: partner.height)
        let shorter = min(size.width, size.height)
        let insetWidth = shorter * insetShare
        let insetSize = CGSize(width: insetWidth, height: insetWidth * CGFloat(own.height) / CGFloat(max(own.width, 1)))
        let margin = shorter * insetMarginShare
        let inset = CGRect(
            origin: CGPoint(x: size.width - margin - insetSize.width, y: size.height - margin - insetSize.height),
            size: insetSize
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: partner).draw(in: CGRect(origin: .zero, size: size))
            UIBezierPath(roundedRect: inset, cornerRadius: insetWidth * insetCornerShare).addClip()
            UIImage(cgImage: own).draw(in: inset)
        }
    }

    static func thumbnail(of image: UIImage) -> Data? {
        let longerSide = max(image.size.width, image.size.height)
        guard longerSide > 0 else { return nil }
        let scale = min(1, thumbnailSide / longerSide)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return image.preparingThumbnail(of: size)?.jpegData(compressionQuality: 0.8)
    }
}
