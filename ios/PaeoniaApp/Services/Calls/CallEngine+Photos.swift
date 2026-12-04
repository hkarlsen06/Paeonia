import CoreImage
import SwiftUI
import UIKit

/// Photos of the call, of its stage as the person arranged it (`CallPhotoLayout`). Each moves like a
/// Live Photo, from just before the shutter to just after it (`CallMotion`).
/// `docs/calling-plan.md` has the decisions.
extension CallEngine {
    /// How long the call says a photo was taken, or did not save.
    static let photoNoticeLinger: Duration = .seconds(4)

    func takePhoto(_ layout: CallPhotoLayout, scale: CGFloat) {
        guard let run, !run.isFinished, let session = center?.session else { return }
        switch session.phase {
        case .active, .reconnecting: break
        case .ringing, .connecting, .ended: return
        }
        let feeds = Dictionary(uniqueKeysWithValues: layout.tiles.map { ($0.video, feed(of: $0.video)) })
        let images = Dictionary(uniqueKeysWithValues: feeds.compactMap { video, feed in
            feed.snapshot(mirrorsCamera: layout.mirrorsCamera(video)).map { (video, $0) }
        })
        guard !images.isEmpty, let keep = center?.keepPhoto else {
            photoNoticeChanged(.failed, in: run)
            return
        }
        center?.session?.photoFlashes += 1
        let callID = run.callID
        let moment = CallMomentRecording(layout: layout, feeds: feeds)
        // The photo lives only in memory until `keep` saves it, a couple of seconds after the
        // shutter, so the app keeps running for it when the person leaves the app meanwhile.
        let background = BackgroundTaskToken(name: "Call photo")
        Task { [weak self] in
            defer { background.end() }
            async let still = CallPhoto.make(layout: layout, images: images, scale: scale)
            let motion = await moment.finish()
            // The memory takes the photo even when the call ended meanwhile.
            guard let photo = await still, let memoryID = await keep(photo.jpeg, motion, callID) else {
                motion.map { try? FileManager.default.removeItem(at: $0.fileURL) }
                self?.photoNoticeChanged(.failed, in: run)
                return
            }
            // The partner hears of the photo only once it saved, so they never hear of one that failed.
            if !run.isFinished { run.media?.sendCapture(.photo) }
            self?.photoNoticeChanged(.taken(id: UUID(), thumbnail: photo.thumbnail, memoryID: memoryID), in: run)
        }
    }

    private func feed(of video: CallStageVideo) -> CallVideoFeed {
        switch video {
        case let .local(lane): localCameraFeeds.lanes[lane]
        case let .partner(lane): partnerCameraFeeds.lanes[lane]
        case .partnerScreen: partnerScreen
        }
    }

    func watchPhotos(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerCapture = { [weak self, weak run] capture in
            guard let self, let run, run === self.run, !run.isFinished else { return }
            center?.session?.photoFlashes += 1
            photoNoticeChanged(.partnerCaptured(capture), in: run)
        }
    }

    /// A screenshot taken while the partner's shared screen is on this phone's display tells the partner, as
    /// a call photo does. One of another screen of the app, with the share's window tucked away, doesn't.
    func observeScreenshots() -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: UIApplication.userDidTakeScreenshotNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let run = self.run, !run.isFinished, let center = self.center,
                      center.session?.isPartnerSharingScreen == true, center.showsPartnerScreen()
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

/// A photo of the call: its stage as the person arranged it (`CallPhotoLayout`), drawn at the display's
/// scale from each video's full-size picture. A JPEG for the memory and a small one for the notice.
nonisolated struct CallPhoto: Sendable {
    static let thumbnailSide: CGFloat = 160

    let jpeg: Data
    let thumbnail: Data

    /// Compressing takes a noticeable moment, so it runs off the main actor.
    @concurrent
    static func make(layout: CallPhotoLayout, images: [CallStageVideo: CGImage], scale: CGFloat) async -> CallPhoto? {
        guard let image = image(layout: layout, images: images, scale: scale),
              let jpeg = ImageCompressor.compress(image)?.data, let thumbnail = thumbnail(of: image)
        else { return nil }
        return CallPhoto(jpeg: jpeg, thumbnail: thumbnail)
    }

    /// The photo itself, `scale` pixels to the point.
    static func image(layout: CallPhotoLayout, images: [CallStageVideo: CGImage], scale: CGFloat) -> UIImage? {
        let size = CGSize(width: (layout.size.width * scale).rounded(), height: (layout.size.height * scale).rounded())
        let canvas = layout.composited(images.mapValues { CIImage(cgImage: $0) }, pixelSize: size)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        return CIContext()
            .createCGImage(canvas, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: sRGB)
            .map { UIImage(cgImage: $0) }
    }

    static func thumbnail(of image: UIImage) -> Data? {
        let longerSide = max(image.size.width, image.size.height)
        guard longerSide > 0 else { return nil }
        let scale = min(1, thumbnailSide / longerSide)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return image.preparingThumbnail(of: size)?.jpegData(compressionQuality: 0.8)
    }
}

/// The frames of the moment around a shutter press, of each picture in the photo's layout. The ones
/// before the shutter are held at once, so a call that ends or a camera that turns off meanwhile
/// still leaves a clip, only shorter.
@MainActor
struct CallMomentRecording {
    private let shutter: TimeInterval
    private let layout: CallPhotoLayout
    private let feeds: [CallStageVideo: CallVideoFeed]
    private let before: [CallStageVideo: CallMotion.Side]
    private let soundBefore: CallSoundHistory.Piece?

    init(layout: CallPhotoLayout, feeds: [CallStageVideo: CallVideoFeed]) {
        let shutter = ProcessInfo.processInfo.systemUptime
        self.shutter = shutter
        self.layout = layout
        self.feeds = feeds
        before = Dictionary(uniqueKeysWithValues: feeds.compactMap { video, feed in
            Self.side(
                of: feed, mirrored: layout.mirrorsCamera(video),
                from: shutter - CallMotion.before, through: shutter).map { (video, $0) }
        })
        soundBefore = CallSoundHistory.shared.piece(from: shutter - CallMotion.before, to: shutter)
        for feed in feeds.values {
            feed.history?.beginCapture()
        }
    }

    /// Waits out the moment after the shutter, and the sound still on its way, and writes the
    /// clip. Photos shows a Live Photo's photo at the middle of its clip, so a moment cut short on
    /// one side, such as by the call ending, is cut as short on the other. When pre-shutter buffering
    /// was paused for heat (`CallFrameHistory.setRecordsBeforeShutter`), the clip keeps the frames
    /// captured after the shutter instead.
    func finish() async -> PreparedVideo? {
        defer {
            for feed in feeds.values {
                feed.history?.endCapture()
            }
        }
        try? await Task.sleep(for: .seconds(CallMotion.after + CallSoundHistory.latestArrival))
        let (start, end) = (shutter.nextUp, shutter + CallMotion.after)
        let sides = feeds.compactMap { video, feed in
            Self.joined(before[video], Self.side(
                of: feed, mirrored: layout.mirrorsCamera(video), from: start, through: end)).map { (video, $0) }
        }
        let times = sides.flatMap { $0.1.frames.map(\.time) }
        guard let first = times.min(), let last = times.max() else { return nil }
        let moment: ClosedRange<TimeInterval>
        let soundStart: TimeInterval
        if before.isEmpty {
            guard last - first >= CallMotion.shortest else { return nil }
            moment = first...last
            soundStart = first
        } else {
            let half = min(shutter - first, last - shutter)
            guard half > 0 else { return nil }
            moment = (shutter - half)...(shutter + half)
            soundStart = shutter - CallMotion.before
        }
        // Taken whole, because the sound just before the shutter had not all arrived when it was
        // pressed. A call that ended meanwhile forgot it, and leaves the sound from before.
        let sound = CallSoundHistory.shared.piece(from: soundStart, to: end) ?? soundBefore
        return await CallMotion.make(
            layout: layout,
            sides: Dictionary(uniqueKeysWithValues: sides),
            moment: moment,
            sound: sound,
            within: CallMotion.writingLimit
        )
    }

    private static func side(
        of feed: CallVideoFeed, mirrored: Bool, from start: TimeInterval, through end: TimeInterval
    ) -> CallMotion.Side? {
        guard let frames = feed.history?.frames(from: start, through: end), !frames.isEmpty else { return nil }
        return CallMotion.Side(frames: frames, isMirrored: feed.showsMirrored && mirrored)
    }

    private static func joined(_ before: CallMotion.Side?, _ after: CallMotion.Side?) -> CallMotion.Side? {
        guard let before else { return after }
        guard let after else { return before }
        return CallMotion.Side(frames: before.frames + after.frames, isMirrored: before.isMirrored)
    }
}
