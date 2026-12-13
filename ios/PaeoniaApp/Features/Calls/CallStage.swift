import SwiftUI

/// The videos on the full call screen: the one that fills it, and the small previews in a corner.
nonisolated struct CallStage: Equatable {
    /// The video that fills the screen. Nil while the partner has no video, when their face and name
    /// show instead.
    let main: CallVideoSource?
    /// The video that shares the screen with `main` (`CallTileArrangement.line`), while this person
    /// sends both cameras to a partner who shows one. Nil while `main` has the screen alone.
    let second: CallVideoSource?
    /// The other videos, in the order they stack from the corner.
    let previews: [CallVideoSource]

    init(main: CallVideoSource?, second: CallVideoSource? = nil, previews: [CallVideoSource]) {
        self.main = main
        self.second = second
        self.previews = previews
    }

    /// Every video on screen, the ones that fill it first.
    var sources: [CallVideoSource] {
        (main.map { [$0] } ?? []) + (second.map { [$0] } ?? []) + previews
    }

    /// `source` fills the screen, alone or sharing it with one other. It takes no tap to swap and no drag.
    func fills(_ source: CallVideoSource) -> Bool {
        source == main || source == second
    }

    /// `source` is the only video on screen, with no other in a preview either.
    func isAlone(_ source: CallVideoSource) -> Bool {
        sources == [source]
    }

    /// Every picture with a tile on screen, the ones of the videos that fill it first.
    func videos(in session: CallSession) -> [CallStageVideo] {
        sources.flatMap { session.arrangement(of: $0).videos }
    }
}

/// The order the person left the three videos in. The first one that is on fills the screen, and
/// the rest stack as previews. A tap on a preview swaps it with the big one, so the two trade places.
/// Each video holds its cameras (`CallTileArrangement`), so a video with two moves as one.
nonisolated struct CallStageOrder: Equatable {
    private(set) var order: [CallVideoSource] = [.partnerScreen, .partner, .local]
    /// The person tapped their own preview while it was the only video, so it fills the screen and the
    /// partner's face is the small tile, until a tap on that tile swaps back.
    private(set) var ownFillsAlone = false

    /// Your own camera fills the screen while there is another video to swap back to, and while
    /// your video call rings out, when it is the only picture there is. Once the partner answers,
    /// it goes back to a preview until their camera or screen can swap with it, or until a tap on it
    /// (`ownFillsAlone`).
    func stage(for session: CallSession) -> CallStage {
        if Self.splits(session) { return CallStage(main: .partner, second: .local, previews: []) }
        let shown = order.filter { Self.isShown($0, in: session) }
        if ownFillsAlone, shown == [.local], !Self.ringsOutAsVideo(session) {
            return CallStage(main: .local, previews: [.partner])
        }
        guard let first = shown.first, first != .local || shown.count > 1 || Self.ringsOutAsVideo(session) else {
            return CallStage(main: nil, previews: shown)
        }
        return CallStage(main: first, previews: Array(shown.dropFirst()))
    }

    /// A camera is large while it fills the screen, alone or in halves, and the partner's also while
    /// it would once they turn it on.
    func camerasShown(in session: CallSession) -> CallCamerasShown {
        let stage = stage(for: session)
        let partnerWouldFill = order.first { $0 == .partner || Self.isShown($0, in: session) } == .partner
        return CallCamerasShown(
            partner: stage.fills(.partner) || partnerWouldFill ? .large : .small,
            own: stage.fills(.local) ? .large : .small
        )
    }

    /// This person's two cameras and the partner's one share the screen, the partner's above or
    /// before, as in FaceTime. A shared screen or the partner's two cameras leave them as they were,
    /// with the person's own cameras in a preview.
    private static func splits(_ session: CallSession) -> Bool {
        isShown(.local, in: session) && isShown(.partner, in: session) && !isShown(.partnerScreen, in: session)
            && session.arrangement(of: .local).isInset && session.arrangement(of: .partner).isWhole
    }

    private static func ringsOutAsVideo(_ session: CallSession) -> Bool {
        session.isVideo && session.direction == .outgoing && session.phase == .ringing
    }

    /// Swaps `source` with the video that fills the screen now.
    mutating func bringForward(_ source: CallVideoSource, in session: CallSession) {
        let stage = stage(for: session)
        let isOwnAlone = stage.main == .local && !Self.isShown(.partner, in: session)
        if stage.main == nil && source == .local || isOwnAlone && source == .partner {
            ownFillsAlone = source == .local
            return
        }
        // A split always draws the partner first, even if the person's camera was already in
        // front. Keep that order when the front camera turns off and the split closes.
        guard let main = stage.main,
              let from = order.firstIndex(of: source), let to = order.firstIndex(of: main), from > to
        else { return }
        order.swapAt(from, to)
    }

    /// The partner shared their screen to show it, so it fills the screen.
    mutating func showPartnerScreen() {
        order.removeAll { $0 == .partnerScreen }
        order.insert(.partnerScreen, at: 0)
    }

    static func isShown(_ source: CallVideoSource, in session: CallSession) -> Bool {
        if case .ended = session.phase { return false }
        return switch source {
        case .partner: session.isPartnerCameraOn
        case .partnerScreen: session.isPartnerSharingScreen
        case .local: session.camera.isOn
        }
    }
}

nonisolated extension CallVideoSource {
    /// A preview covers the same area as a 104 by 152 point tile, in the shape of its picture.
    static let previewArea: CGFloat = 104 * 152
    /// An upright phone's screen, the shape a shared screen takes until its first picture arrives.
    static let phoneScreenAspectRatio: CGFloat = 9 / 19.5
    static let previewRadius = PaeoniaRadius.radius20
    /// An iPhone's screen corners measured against its width, such as 55 pt on a 393 pt wide phone
    /// and 62 pt on a 440 pt one. iOS has no public value for it, and the partner's phone could be
    /// any of them, so the big shared screen rounds at this share of its width.
    private static let phoneScreenCornerShare: CGFloat = 0.14

    /// The corner radius of this video's tile, of width `width`. The partner's shared screen rounds
    /// like a phone's screen while it is the big video. The other big videos fill the screen, square
    /// to its edges.
    func cornerRadius(isMain: Bool, width: CGFloat) -> CGFloat {
        guard isMain else { return Self.previewRadius }
        return self == .partnerScreen ? width * Self.phoneScreenCornerShare : 0
    }

    /// The preview's size, upright as the person holds the phone, in the shape of its pictures. Your
    /// own camera is wide while the phone is on its side, because the camera then sends wide pictures.
    func previewSize(in session: CallSession, sideways: Bool) -> CGSize {
        let arrangement = session.arrangement(of: self)
        let framing = self == .local ? session.localViewfinderFraming : nil
        let frameRatio = arrangement.previewAspectRatio(sideways: sideways) {
            session.layoutAspectRatio(of: $0, sideways: sideways)
        }
        let ratio = framing.map { $0.size.width / $0.size.height } ?? frameRatio
        return CGSize(width: (Self.previewArea * ratio).squareRoot(), height: (Self.previewArea / ratio).squareRoot())
    }
}

extension CallVideoSource {
    func accessibilityLabel(partnerName: String) -> Text {
        switch self {
        case .local: Text(.callsYourCamera)
        case .partner: Text(.callsPartnerCamera(partnerName))
        case .partnerScreen: Text(.callsPartnerScreen(partnerName))
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .local: "calls.video.local"
        case .partner: "calls.video.partner"
        case .partnerScreen: "calls.video.partnerScreen"
        }
    }
}

extension CallStageVideo {
    /// `isMain` is the picture that fills its video's tile. The other one of two is the video's
    /// other camera.
    func accessibilityLabel(partnerName: String, isMain: Bool) -> Text {
        switch self {
        case .local: Text(isMain ? .callsYourCamera : .callsYourOtherCamera)
        case .partner: Text(isMain ? .callsPartnerCamera(partnerName) : .callsPartnerOtherCamera(partnerName))
        case .partnerScreen: source.accessibilityLabel(partnerName: partnerName)
        }
    }

    func accessibilityIdentifier(isMain: Bool) -> String {
        isMain ? source.accessibilityIdentifier : source.accessibilityIdentifier + ".other"
    }
}
