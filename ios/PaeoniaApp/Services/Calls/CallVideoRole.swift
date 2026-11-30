import Foundation
@preconcurrency import LiveKitWebRTC

/// One of the two streams a phone sends its cameras on. A lane carries whichever lens the sender
/// puts on it, and it keeps its media section and its track for the whole call. The raw value is
/// its name in the relay's `camera` message (`CallSignal`).
nonisolated enum CallCameraLane: String, CaseIterable, Codable, Hashable, Sendable {
    case first
    case second
}

/// One value for each camera lane, so a fact about a lane is never a pair of fields or a lookup
/// that can miss.
nonisolated struct CallByLane<Value> {
    var first: Value
    var second: Value

    init(first: Value, second: Value) {
        self.first = first
        self.second = second
    }

    init(repeating value: Value) {
        self.init(first: value, second: value)
    }

    init(_ make: (CallCameraLane) -> Value) {
        self.init(first: make(.first), second: make(.second))
    }

    subscript(lane: CallCameraLane) -> Value {
        get {
            switch lane {
            case .first: first
            case .second: second
            }
        }
        set {
            switch lane {
            case .first: first = newValue
            case .second: second = newValue
            }
        }
    }

    func map<T>(_ transform: (Value) -> T) -> CallByLane<T> {
        CallByLane<T>(first: transform(first), second: transform(second))
    }

    /// The first lane, in `CallCameraLane.allCases` order, whose value passes.
    func firstLane(where test: (Value) -> Bool) -> CallCameraLane? {
        CallCameraLane.allCases.first { test(self[$0]) }
    }
}

nonisolated extension CallByLane: Equatable where Value: Equatable {}
nonisolated extension CallByLane: Sendable where Value: Sendable {}

/// While both cameras send, the main camera sends a tall 3:4 picture and the other one fills the
/// strip the other phone's screen has for it, each as the phone is held, as FaceTime splits them. A
/// lone camera sends the strip while the partner sends both, so it shows whole in the strip their
/// screen gives it. While either phone is turned, every one of these pictures is a square instead
/// (`CallCameraPlan.crop`), so a turned screen shows two equal squares side by side and an upright one
/// stacks them. Each screen shows the pictures whole, and each person sees of themselves what the
/// other sees. The crop is a centered window in the buffer, which the encoder honors without a copy
/// and the viewfinder copies out (`CallVideoFeed`).
nonisolated enum CallCameraCrop: Equatable, Sendable {
    case main
    /// The shape the receiving screen asked for (`CallStripShape`), width over height.
    case strip(CGFloat)
    case square

    /// Width over height, upright as the phone is held, which a lane's picture has before its first
    /// frame.
    var aspectRatio: CGFloat {
        switch self {
        case .main: 3 / 4
        case let .strip(ratio): ratio
        case .square: 1
        }
    }

    /// The shape of one of both cameras' pictures, the main one's or the other's, which fills the
    /// `strip` the partner's screen has.
    static func ofBothCameras(isMain: Bool, usesSquares: Bool, strip: CGFloat) -> Self {
        usesSquares ? .square : isMain ? .main : .strip(strip)
    }

    /// The centered window of a `width` by `height` frame that shows this shape once the frame turns
    /// by `rotation`, in even pixels, because a 4:2:0 buffer can't start or end on an odd one. A tap
    /// to focus maps through the same window.
    func window(width: Int, height: Int, rotation: LKRTCVideoRotation) -> CGRect {
        let turned = rotation == ._90 || rotation == ._270
        let ratio = turned ? 1 / aspectRatio : aspectRatio
        let (across, down) = CGFloat(width) / CGFloat(height) > ratio
            ? (Int((CGFloat(height) * ratio).rounded()) & ~1, height & ~1)
            : (width & ~1, Int((CGFloat(width) / ratio).rounded()) & ~1)
        return CGRect(x: (width - across) / 2 & ~1, y: (height - down) / 2 & ~1, width: across, height: down)
    }

    func crop(_ buffer: LKRTCCVPixelBuffer, rotation: LKRTCVideoRotation) -> LKRTCCVPixelBuffer {
        let window = window(width: Int(buffer.cropWidth), height: Int(buffer.cropHeight), rotation: rotation)
        let (width, height) = (Int32(window.width), Int32(window.height))
        return LKRTCCVPixelBuffer(
            pixelBuffer: buffer.pixelBuffer,
            adaptedWidth: width,
            adaptedHeight: height,
            cropWidth: width,
            cropHeight: height,
            cropX: buffer.cropX + Int32(window.minX),
            cropY: buffer.cropY + Int32(window.minY)
        )
    }
}

/// One video stream of the call, the same on both phones.
///
/// `allCases` is the order of the offer's video media sections after audio. Nothing else may list
/// the roles or count video transceivers: every place that turns a section's position into a role
/// goes through `CallVideoSections`.
nonisolated enum CallVideoRole: Hashable, Sendable, CaseIterable {
    case camera(CallCameraLane)
    case screen

    static let allCases: [Self] = [.camera(.first), .screen, .camera(.second)]

    /// The role's key in the quality report and in `scripts/call-reports`. The backend's
    /// `callQualityReport` lists the same three.
    var reportKey: String {
        switch self {
        case let .camera(lane): "\(lane.rawValue)_camera"
        case .screen: "screen"
        }
    }
}

/// One value for each video role, so a fact about a stream is never a field of its own or a lookup
/// that can miss.
nonisolated struct CallByRole<Value> {
    var cameras: CallByLane<Value>
    var screen: Value

    init(cameras: CallByLane<Value>, screen: Value) {
        self.cameras = cameras
        self.screen = screen
    }

    init(repeating value: Value) {
        self.init(cameras: CallByLane(repeating: value), screen: value)
    }

    subscript(role: CallVideoRole) -> Value {
        get {
            switch role {
            case let .camera(lane): cameras[lane]
            case .screen: screen
            }
        }
        set {
            switch role {
            case let .camera(lane): cameras[lane] = newValue
            case .screen: screen = newValue
            }
        }
    }
}

nonisolated extension CallByRole: Equatable where Value: Equatable {}
nonisolated extension CallByRole: Sendable where Value: Sendable {}

/// The call's video transceivers by role, read from one connection. Built fresh wherever it is
/// needed, so a replaced connection never leaves a stale copy.
nonisolated struct CallVideoSections {
    let transceivers: [CallVideoRole: LKRTCRtpTransceiver]

    /// Section ids by role are known once the connection has a description. Stats name a section
    /// by it.
    var roleByMid: [String: CallVideoRole] {
        Dictionary(uniqueKeysWithValues: transceivers.compactMap { role, transceiver in
            transceiver.mid.isEmpty ? nil : (transceiver.mid, role)
        })
    }

    /// Nil unless the connection has exactly the table's video sections. The answerer refuses
    /// an offer with another count, such as one from a build with another table.
    init?(_ transceivers: [LKRTCRtpTransceiver]) {
        let videos = transceivers.filter { $0.mediaType == .video }
        guard videos.count == CallVideoRole.allCases.count else { return nil }
        self.transceivers = Dictionary(uniqueKeysWithValues: zip(CallVideoRole.allCases, videos).map { ($0, $1) })
    }

    /// The offerer's sections, added in table order after its audio.
    static func add(to connection: LKRTCPeerConnection, init transceiverInit: LKRTCRtpTransceiverInit) -> Self? {
        for _ in CallVideoRole.allCases {
            guard connection.addTransceiver(of: .video, init: transceiverInit) != nil else { return nil }
        }
        return Self(connection.transceivers)
    }
}

/// The shape of the strip a screen shows the other phone's second picture in, which the other
/// phone crops that picture to (`CallCameraCrop.strip`). Each phone tells the other its own with
/// its hold (`CallSignal.Message.hold`), and the other shows the fallback until it has heard.
nonisolated enum CallStripShape {
    static let fallback: CGFloat = 4 / 3
    /// What a camera's picture can be cut to, wider than the widest tablet strip and taller than the
    /// tallest.
    static let allowed: ClosedRange<CGFloat> = 0.5...2.5

    /// `ratio` as sent: to the hundredth, so a layout that moves a point doesn't cut a new crop, and
    /// within what a picture can be cut to.
    static func sent(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite else { return fallback }
        return min(max((ratio * 100).rounded() / 100, allowed.lowerBound), allowed.upperBound)
    }
}
