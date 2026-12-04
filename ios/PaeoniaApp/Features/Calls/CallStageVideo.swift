import SwiftUI

/// One picture the stage draws: a camera lane of this person's own or of the partner's, or the
/// partner's screen. A picture keeps its one UIKit view for as long as it shows, through every
/// change of arrangement, so it moves from one place to another and never starts over.
nonisolated enum CallStageVideo: Hashable, Sendable {
    case local(CallCameraLane)
    case partner(CallCameraLane)
    case partnerScreen

    /// The stage's video that holds this picture.
    var source: CallVideoSource {
        switch self {
        case .local: .local
        case .partner: .partner
        case .partnerScreen: .partnerScreen
        }
    }
}

/// How one video of the stage holds its pictures. The geometry that places them is `cells(in:)`,
/// which the call screen, Picture in Picture and the photos use.
nonisolated enum CallTileArrangement: Equatable, Sendable {
    /// One picture. A camera fills its tile, or shows whole when held the other way from the
    /// screen (`CallStageLayout.camera`).
    case whole(CallStageVideo)
    /// The partner's two cameras, each in its crop's shape (`CallCameraCrop`): `main` above `other`,
    /// which fills the rest of the screen, while the stage is tall and before it while it is wide, as in
    /// FaceTime (`CallTileArrangement.line`).
    case split(main: CallStageVideo, other: CallStageVideo)
    /// This person's two cameras: `main` whole, and `inset` small in a corner of it.
    case inset(main: CallStageVideo, inset: CallStageVideo)

    /// Every picture, the main one first.
    var videos: [CallStageVideo] {
        switch self {
        case let .whole(video): [video]
        case let .split(main, other): [main, other]
        case let .inset(main, inset): [main, inset]
        }
    }

    /// The picture that fills the tile, which the video's controls act on: a tap focuses it, a
    /// pinch zooms it and the flip button sits on it.
    var main: CallStageVideo {
        switch self {
        case let .whole(video), let .split(video, _), let .inset(video, _): video
        }
    }

    var isWhole: Bool {
        if case .whole = self { true } else { false }
    }

    var isSplit: Bool {
        if case .split = self { true } else { false }
    }

    var isInset: Bool {
        if case .inset = self { true } else { false }
    }
}

nonisolated extension CallSession {
    var localViewfinderFraming: CallCameraFraming? {
        let cameras = shownLocalCameras
        guard let framing = viewfinderFraming, framing[cameras.main] != nil,
              cameras.sendsBoth || framing[cameras.main.other] == nil
        else { return nil }
        return framing
    }

    func arrangement(of source: CallVideoSource) -> CallTileArrangement {
        switch source {
        case .local:
            let cameras = shownLocalCameras
            guard cameras.sendsBoth else { return .whole(.local(cameras.main)) }
            return .inset(main: .local(cameras.main), inset: .local(cameras.main.other))
        case .partner:
            let cameras = partnerCameras
            guard cameras.sendsBoth else { return .whole(.partner(cameras.main)) }
            return .split(main: .partner(cameras.main), other: .partner(cameras.main.other))
        case .partnerScreen:
            return .whole(.partnerScreen)
        }
    }

    /// The lens whose frames `video` shows, which is the lane's whatever the stage draws as main. Nil
    /// for a picture that is not this person's camera, or whose camera is off.
    func lens(of video: CallStageVideo) -> CallCameraLens? {
        guard case let .local(lane) = video else { return nil }
        return localCameras.lenses[lane]
    }

    /// The crop every view of `video` shows, on both phones (`CallCameraCrop`), or nil for none: this
    /// person's lanes as their plan has them, from the tap, and the partner's as this screen lays them out,
    /// the main of their two cameras in its 3:4 picture and the strip in the shape this screen asked for.
    func crop(of video: CallStageVideo) -> CallCameraCrop? {
        switch video {
        case let .local(lane):
            let plan = localCameras.plan
            return (localCameras.planned[lane] ?? localCameras.lenses[lane]).flatMap { plan.crop(of: $0) }
        case let .partner(lane):
            if partnerCameras.sendsBoth {
                return .ofBothCameras(isMain: lane == partnerCameras.main, strip: stripShape)
            }
            return laysOutInStrip(lane) ? .strip(stripShape) : nil
        case .partnerScreen:
            return nil
        }
    }

    /// The partner's `video` crops at capture to the shape this screen gives it (`CallCameraSending.anyShape`),
    /// so it takes all the room it has, in any shape (`CallTileArrangement.Want.room`).
    func takesAnyShape(_ video: CallStageVideo) -> Bool {
        if case let .partner(lane) = video { lane == partnerCameras.anyShape } else { false }
    }

    /// The picture in the strip takes any shape: the partner's lane that this screen lays out there.
    var stripTakesAnyShape: Bool {
        partnerCameras.anyShape.map(laysOutInStrip) ?? false
    }

    /// The stage lays the partner's `lane` out in the strip: the other of their two cameras, or their lone
    /// camera beside this person's two.
    func laysOutInStrip(_ lane: CallCameraLane) -> Bool {
        partnerCameras.sendsBoth
            ? lane != partnerCameras.main
            : lane == partnerCameras.main && shownLocalCameras.sendsBoth
    }

    /// What the flip button does now, for VoiceOver: what runs after it (`CallCameraChoice.flip`), both cameras or
    /// the one camera that runs while something stops both.
    var flipHint: LocalizedStringResource {
        let block = localCameras.plan.bothBlock
        var next = camera
        next.flip(block)
        if next.mode.isBoth, block == nil { return .callsFlipCameraToBoth }
        return next.mode.main == .back ? .callsFlipCameraToBack : .callsFlipCameraToFront
    }

    /// The main picture of this person's cameras and of the partner's as each phone holds it, which is wide
    /// while that phone is on its side (`CallCameraCrop.main`).
    var ownMainRatio: CGFloat { CallCameraCrop.main.aspectRatio(sideways: isTurned) }
    var partnerMainRatio: CGFloat { CallCameraCrop.main.aspectRatio(sideways: partnerIsTurned) }

    /// The main picture of the phone whose two cameras the stage draws: this person's from the tap, as
    /// the stage draws them (`shownLocalCameras`), which a lone partner camera shows beside, and
    /// otherwise the partner's.
    var bothMainRatio: CGFloat {
        shownLocalCameras.sendsBoth ? ownMainRatio : partnerMainRatio
    }

    /// The width of `video` over its height as its frames stand upright, or nil before its first one.
    func frameAspectRatio(of video: CallStageVideo) -> CGFloat? {
        switch video {
        case let .local(lane): localAspectRatios[lane]
        case let .partner(lane): partnerPictures[lane].aspectRatio
        case .partnerScreen: partnerScreenAspectRatio
        }
    }

    /// The shape to lay `video` out in: its crop's (`crop(of:)`), which this person's own camera takes from the
    /// moment the plan changes and the partner's from their `camera` message, so both stages land in it as
    /// they slide, whatever frames show meanwhile. A camera with no crop takes its frames' shape, and before
    /// its first one a camera's capture shape, which is wide while the phone is on its side (`sideways`).
    func layoutAspectRatio(of video: CallStageVideo, sideways: Bool) -> CGFloat {
        if let crop = crop(of: video) {
            return crop.aspectRatio(sideways: video.source == .local ? isTurned : partnerIsTurned)
        }
        if let known = frameAspectRatio(of: video) { return known }
        switch video {
        case .local:
            return sideways ? 16 / 9 : 9 / 16
        case .partner:
            return 104 / 152
        case .partnerScreen:
            return CallVideoSource.phoneScreenAspectRatio
        }
    }
}
