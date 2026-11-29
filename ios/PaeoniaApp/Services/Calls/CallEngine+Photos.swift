import SwiftUI
import UIKit

/// Photos of the call, of the partner's video with this person's camera in a corner. Each moves
/// like a Live Photo, from just before the shutter to just after it (`CallMotion`).
/// `docs/calling-plan.md` has the decisions.
extension CallEngine {
    /// How long the call says a photo was taken, or did not save.
    static let photoNoticeLinger: Duration = .seconds(4)

    func takePhoto(corner: CallPreviewCorner) {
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
        run.media?.sendCapture(.photo)
        center?.session?.photoFlashes += 1
        let callID = run.callID
        let moment = CallMomentRecording(
            partner: partnerVideo, own: session.isCameraOn ? localVideo : nil, corner: corner
        )
        // The photo lives only in memory until `keep` saves it, a couple of seconds after the
        // shutter, so the app keeps running for it when the person leaves the app meanwhile.
        let background = BackgroundTaskToken(name: "Call photo")
        Task { [weak self] in
            defer { background.end() }
            async let still = CallPhoto.make(partner: frame, own: own, corner: corner)
            let motion = await moment.finish()
            // The memory takes the photo even when the call ended meanwhile.
            guard let photo = await still, let memoryID = await keep(photo.jpeg, motion, callID) else {
                motion.map { try? FileManager.default.removeItem(at: $0.fileURL) }
                self?.photoNoticeChanged(.failed, in: run)
                return
            }
            self?.photoNoticeChanged(.taken(id: UUID(), thumbnail: photo.thumbnail, memoryID: memoryID), in: run)
        }
    }

    func watchPhotos(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerCapture = { [weak self, weak run] capture in
            guard let self, let run, run === self.run, !run.isFinished else { return }
            center?.session?.photoFlashes += 1
            photoNoticeChanged(.partnerCaptured(capture), in: run)
        }
    }

    /// A screenshot taken while the partner's shared screen is on this phone tells the partner, as
    /// a call photo does.
    func observeScreenshots() -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: UIApplication.userDidTakeScreenshotNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let run = self.run, !run.isFinished,
                      self.center?.session?.isPartnerSharingScreen == true
                else { return }
                run.media?.sendCapture(.screenshot)
            }
        }
    }

    /// Each notice replaces the one before and shows for `photoNoticeLinger`.
    func photoNoticeChanged(_ notice: CallPhotoNotice?, in run: CallRun) {
        guard run === self.run, !run.isFinished, let center, center.session != nil else { return }
        center.session?.photoNotice = notice
        pictureInPicture.setPhotoNotice(notice)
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

/// A photo of the call: the partner's video, with this person's camera in the corner the call screen
/// shows it in, when it is on. A JPEG for the memory and a small one for the notice.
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
    static func make(partner: CGImage, own: CGImage?, corner: CallPreviewCorner) async -> CallPhoto? {
        let image = own.map { compose(partner: partner, own: $0, corner: corner) } ?? UIImage(cgImage: partner)
        guard let jpeg = ImageCompressor.compress(image)?.data, let thumbnail = thumbnail(of: image) else {
            return nil
        }
        return CallPhoto(jpeg: jpeg, thumbnail: thumbnail)
    }

    static func compose(partner: CGImage, own: CGImage, corner: CallPreviewCorner) -> UIImage {
        let size = CGSize(width: partner.width, height: partner.height)
        let inset = insetFrame(own: CGSize(width: own.width, height: own.height), in: size, corner: corner)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: partner).draw(in: CGRect(origin: .zero, size: size))
            UIBezierPath(roundedRect: inset, cornerRadius: inset.width * insetCornerShare).addClip()
            UIImage(cgImage: own).draw(in: inset)
        }
    }

    /// Where the person's own picture goes in a photo or clip of `size`, measured from its top left.
    /// The call screen's corner is the photo's too, because both show the partner's video upright.
    static func insetFrame(own: CGSize, in size: CGSize, corner: CallPreviewCorner) -> CGRect {
        let shorter = min(size.width, size.height)
        let width = shorter * insetShare
        let height = width * own.height / max(own.width, 1)
        let margin = shorter * insetMarginShare
        return CGRect(
            x: corner.horizontal == .leading ? margin : size.width - margin - width,
            y: corner.vertical == .top ? margin : size.height - margin - height,
            width: width, height: height
        )
    }

    static func thumbnail(of image: UIImage) -> Data? {
        let longerSide = max(image.size.width, image.size.height)
        guard longerSide > 0 else { return nil }
        let scale = min(1, thumbnailSide / longerSide)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return image.preparingThumbnail(of: size)?.jpegData(compressionQuality: 0.8)
    }
}

/// The frames of the moment around a shutter press. The ones before the shutter are held at once,
/// so a call that ends or a camera that turns off meanwhile still leaves a clip, only shorter.
@MainActor
struct CallMomentRecording {
    private let shutter: TimeInterval
    private let partner: CallVideoFeed
    private let own: CallVideoFeed?
    private let corner: CallPreviewCorner
    private let partnerBefore: CallMotion.Side?
    private let ownBefore: CallMotion.Side?
    private let soundBefore: CallSoundHistory.Piece?

    init(partner: CallVideoFeed, own: CallVideoFeed?, corner: CallPreviewCorner) {
        let shutter = ProcessInfo.processInfo.systemUptime
        self.shutter = shutter
        self.partner = partner
        self.own = own
        self.corner = corner
        partnerBefore = Self.side(of: partner, from: shutter - CallMotion.before, through: shutter)
        ownBefore = own.flatMap { Self.side(of: $0, from: shutter - CallMotion.before, through: shutter) }
        soundBefore = CallSoundHistory.shared.piece(from: shutter - CallMotion.before, to: shutter)
    }

    /// Waits out the moment after the shutter, and the sound still on its way, and writes the
    /// clip. Photos shows a Live Photo's photo at the middle of its clip, so a moment cut short on
    /// one side, such as by the call ending, is cut as short on the other.
    func finish() async -> PreparedVideo? {
        try? await Task.sleep(for: .seconds(CallMotion.after + CallSoundHistory.latestArrival))
        let (start, end) = (shutter.nextUp, shutter + CallMotion.after)
        guard let partnerSide = Self.joined(partnerBefore, Self.side(of: partner, from: start, through: end)),
              let first = partnerSide.frames.first, let last = partnerSide.frames.last
        else { return nil }
        let ownSide = Self.joined(ownBefore, own.flatMap { Self.side(of: $0, from: start, through: end) })
        let half = min(shutter - first.time, last.time - shutter)
        guard half > 0 else { return nil }
        let moment = (shutter - half)...(shutter + half)
        // Taken whole, because the sound just before the shutter had not all arrived when it was
        // pressed. A call that ended meanwhile forgot it, and leaves the sound from before.
        let sound = CallSoundHistory.shared.piece(from: shutter - CallMotion.before, to: end) ?? soundBefore
        return await CallMotion.make(
            partner: partnerSide.keeping(moment),
            own: ownSide?.keeping(moment),
            corner: corner,
            sound: sound,
            within: CallMotion.writingLimit
        )
    }

    private static func side(
        of feed: CallVideoFeed, from start: TimeInterval, through end: TimeInterval
    ) -> CallMotion.Side? {
        guard let frames = feed.history?.frames(from: start, through: end), !frames.isEmpty else { return nil }
        return CallMotion.Side(frames: frames, isMirrored: feed.showsMirrored)
    }

    private static func joined(_ before: CallMotion.Side?, _ after: CallMotion.Side?) -> CallMotion.Side? {
        guard let before else { return after }
        guard let after else { return before }
        return CallMotion.Side(frames: before.frames + after.frames, isMirrored: before.isMirrored)
    }
}
