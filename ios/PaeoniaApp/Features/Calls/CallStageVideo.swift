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
    /// The partner's two cameras, each whole in its crop's shape (`CallCameraCrop`): `main` above `other`,
    /// which fills the rest of the screen, while the stage is tall and before it while it is wide, as in
    /// FaceTime (`CallTileArrangement.line`).
    case split(main: CallStageVideo, other: CallStageVideo)
    /// This person's two cameras: `main` whole, and `inset` small in a corner of it, except in a preview,
    /// which shows `main` alone.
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

    /// The pictures of `video` come from a crop the sender chose, which the plan knows for this
    /// person's cameras and the partner's signal says for theirs, whatever their size.
    func isCrop(_ video: CallStageVideo) -> Bool {
        switch video {
        case let .local(lane): shownCrops.local[lane]
        case let .partner(lane): shownCrops.partner[lane]
        case .partnerScreen: false
        }
    }

    /// The partner's lone camera is still cut to the strip this screen asked for while it drew this person's
    /// pair, which it no longer draws, so the partner's next frames come uncut. Until they do, the stage lays
    /// it out in their uncut shape (`partnerUncutRatio`) and fills that with the cut picture, so it lands in
    /// one motion and the uncut frames take over in place.
    func isUncutting(_ video: CallStageVideo) -> Bool {
        guard case let .partner(lane) = video, !partnerCameras.sendsBoth, lane == partnerCameras.main else {
            return false
        }
        return !shownLocalCameras.sendsBoth && isCrop(video)
    }

    /// The stage lays the partner's `lane` out in the strip: the other of their two cameras, or their lone
    /// camera beside this person's two.
    func laysOutInStrip(_ lane: CallCameraLane) -> Bool {
        partnerCameras.sendsBoth
            ? lane != partnerCameras.main
            : lane == partnerCameras.main && shownLocalCameras.sendsBoth
    }

    /// The shape the partner's lone camera sends uncut, as their phone is held.
    var partnerUncutRatio: CGFloat { partnerIsTurned ? 16 / 9 : 9 / 16 }

    /// Which pictures take all the room the others leave on a screen two pictures share: a picture cut to a
    /// strip, and one that isn't cut at all. A photo's canvas is not the screen (`stripsFill` false), so its
    /// cut pictures keep their shape.
    func fillsRoom(stripsFill: Bool) -> (CallStageVideo) -> Bool {
        { video in stripsFill || !self.isCrop(video) }
    }

    /// What the flip button does now, for VoiceOver: from the front camera to both, or to the back
    /// camera alone while something stops both, and from the back camera back to the front one.
    var flipHint: LocalizedStringResource {
        switch localCameras.plan.mode {
        case .single(.front), nil: localCameras.plan.bothBlock == nil ? .callsFlipCameraToBoth : .callsFlipCameraToBack
        case .single(.back), .both: .callsFlipCameraToFront
        }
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

    /// The shape to lay `video` out in. This person's own camera takes the shape the plan sends it in
    /// from the moment the plan changes, its crop's (`CallCameraCrop`), so the stage lands in it as it
    /// turns and a camera that restarts into the crop changes nothing after. An uncut camera takes its
    /// frames' shape, and before its first one a camera's capture shape, which is wide while the phone
    /// is on its side (`sideways`). The partner's pair takes the shapes their `camera` message says, because
    /// on a swap their phone cuts both lanes at once and the frames come before the message, so tiles
    /// shaped from the frames reshaped in place and then traded places. The partner's lone camera takes its
    /// frames' shape, or before the first the shape it sends in.
    func layoutAspectRatio(of video: CallStageVideo, sideways: Bool) -> CGFloat {
        if case let .local(lane) = video {
            let plan = localCameras.plan
            if let lens = localCameras.planned[lane] ?? localCameras.lenses[lane], let crop = plan.crop(of: lens) {
                return crop.aspectRatio(sideways: isTurned)
            }
            if let known = localAspectRatios[lane], !isCrop(video) { return known }
            let crop = plan.mode.flatMap { plan.crop(of: $0.main) }
            return crop?.aspectRatio(sideways: isTurned) ?? (sideways ? 16 / 9 : 9 / 16)
        }
        if case let .partner(lane) = video, partnerCameras.sendsBoth {
            return CallCameraCrop.ofBothCameras(isMain: lane == partnerCameras.main, strip: stripShape)
                .aspectRatio(sideways: partnerIsTurned)
        }
        if let known = isUncutting(video) ? partnerUncutRatio : frameAspectRatio(of: video) { return known }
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
