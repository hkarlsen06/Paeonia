import Foundation

/// One call setup message on the relay, sent as `{"call": {...}}` next to the drawing and game
/// messages that share the socket code. `call_id` names the call, so a message for another call
/// is ignored.
nonisolated struct CallSignal: Equatable, Sendable {
    nonisolated enum Message: Equatable, Sendable {
        /// The caller's session description. A later offer restarts the connection. `number`
        /// goes up with each offer from one connection, from a random start, so two of a
        /// person's devices never send offers with the same number.
        case offer(sdp: String, number: Int)
        /// Carries the `number` of the offer it answers, so the caller can drop an answer to an
        /// offer it already replaced.
        case answer(sdp: String, number: Int)
        case candidate(CallIceCandidate)
        /// What each of the sender's camera lanes sends, the lane of their main camera, which this phone
        /// shows, as the sender's stage draws them from the tap, and the lane whose camera crops to any shape
        /// (`CallCameraSending.anyShape`). Sent as `"first": "on", "second": "starting", "main": "second"`,
        /// and `"any_shape": "second"` while one does.
        case camera(CallCameraSending)
        /// Whether the sender holds their phone on its side, which makes their main picture of both
        /// cameras wide, so the receiver's screen splits itself around it (`CallTileArrangement.line`), and
        /// the shape of the strip the sender's screen shows the receiver's second picture in, which the
        /// receiver's own views show it in too (`CallStripShape`), and of the sender's screen as their person
        /// sees it, which a lone camera of the receiver's fills, so the square front camera sends that shape
        /// (`CallFrameShape`). Sent as `"turned": true, "strip": 1.22, "screen": 0.5`, with no `screen` before
        /// it has one.
        case hold(isTurned: Bool, shapes: CallScreenShapes)
        case framing(CallCameraFraming?)
        /// Whether what the sender sends reaches this phone badly (`CallConnectionHealth`).
        case connection(isWeak: Bool)
        /// The sender started or stopped sharing their screen. `turn` is the running share's turn
        /// (`CallTurns`), and nil when the share stopped. `sideways` is how the sender's phone lies from the
        /// screen it shares, which this phone offers to turn the share by, or turns it by when the sender's face
        /// said so (`CallSharedScreenTurn`), and none while it shares none. Sent as
        /// `"turn": 3, "sideways": "left", "by_face": true`, with no `sideways` for none and no `by_face` for false.
        case screen(turn: Int?, sideways: CallShareSideways)
        /// The sender started or stopped sending both cameras. `turn` is the running start's turn
        /// (`CallTurns`), and nil when they stopped. Only one phone sends both, so the one with the lower
        /// turn goes back to its front camera. Sent as `"type": "both", "turn": 3`.
        case bothCameras(turn: Int?)
        /// The sender took a photo of this phone's video, or a screenshot while this phone's shared
        /// screen showed on theirs. The capture names the message's type.
        case capture(CallCapture)
        /// The sender sent a heart from Together. Each phone sends at
        /// most 3 a second and plays at most 3 a second (`CallHeartRate`).
        case heart
        /// The sender opened something to do together during the call (`CallTogether`). `turn` numbers a
        /// round the sender moved to (`CallRoundTurns`), and is nil for everything else. Sent as `"turn": 3`.
        case together(CallTogether, turn: Int?)
        /// Sleep mode as the sender has it. Either phone changes it, and the newest change wins
        /// (`CallSleep.receive`).
        case sleep(CallSleepWire)
        /// Whether the sender's person seems to sleep, with the sender's own counter (`CallSleep`).
        case rest(CallRest, counter: Int)
        /// How big the sender shows this phone's camera, or would once it turns on.
        case shown(CallShownSize)
        /// Whether the sender's phone is warm or hot and asks this phone to cap its video to reduce decode
        /// and radio load (`CallVideoLimits.partnerThermalCap`), sent as `"type": "thermal_cap", "on": true`.
        case thermalCap(Bool)
        /// Whether the sender muted their microphone, sent as `"type": "muted", "on": true`.
        case muted(Bool)
        /// From the answering phone: its connection dropped, so the caller should offer again.
        case restart
        /// From the answering phone: what it sends changed (`CallSendPlan`), so the caller should offer again on the
        /// same network path, without RED while `leanAudio`. Sent as `"type": "renegotiate", "lean_audio": true`.
        case renegotiate(leanAudio: Bool)
        /// Whether the sender's upload is weak (`CallUplink.isUploadWeak`), so this phone sends it less video
        /// (`CallVideoLimits.partnerWeakUpload`). Sent as `"type": "upload", "weak": true`.
        case upload(isWeak: Bool)
    }

    let callID: UUID
    /// The sender's `LiveCall.devicesVersion`, the newest at which the server had its person in
    /// the call on it. A device a call moved away from has an older one than the device it moved
    /// to, so its late offers and answers are dropped.
    let devicesVersion: Int
    let message: Message
}

nonisolated struct CallIceCandidate: Equatable, Sendable {
    let sdp: String
    let sdpMid: String?
    let sdpMLineIndex: Int32
}

/// How a call message travels:
/// `{"call": {"call_id": "…", "devices_version": 3, "type": "offer", "sdp": "…", "offer_number": 7}}`.
nonisolated struct CallLiveEnvelope: Codable, Sendable {
    let call: CallSignal
}

/// Reads only whether the `call` key is there, so the connection can route a message before
/// anyone decodes it.
nonisolated struct CallLiveEnvelopeTag: Decodable {
    private enum CodingKeys: String, CodingKey {
        case call
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.call) else {
            throw DecodingError.keyNotFound(
                CodingKeys.call,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Not a call message")
            )
        }
    }
}

nonisolated extension CallSignal: Codable {
    /// Not private, so `CallSignal+Together.swift` can read the together fields.
    enum CodingKeys: String, CodingKey {
        case callID = "call_id"
        case devicesVersion = "devices_version"
        case type
        case sdp
        case offerNumber = "offer_number"
        case candidate
        case sdpMid = "sdp_mid"
        case sdpMLineIndex = "sdp_m_line_index"
        case firstCamera = "first"
        case secondCamera = "second"
        case mainCamera = "main"
        case isTurned = "turned"
        case strip
        case screen
        case framing
        case anyShape = "any_shape"
        case isWeak = "weak"
        case turn
        case sideways
        case isFaces = "by_face"
        case together = "what"
        case topic
        case questionID = "question_id"
        case memoryID = "memory_id"
        case isOn = "on"
        case endsIn = "ends_in"
        case version
        case rest
        case counter
        case size
        case leanAudio = "lean_audio"
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        callID = try container.decode(UUID.self, forKey: .callID)
        devicesVersion = try container.decode(Int.self, forKey: .devicesVersion)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "offer":
            message = try .offer(
                sdp: container.decode(String.self, forKey: .sdp),
                number: container.decode(Int.self, forKey: .offerNumber)
            )
        case "answer":
            message = try .answer(
                sdp: container.decode(String.self, forKey: .sdp),
                number: container.decode(Int.self, forKey: .offerNumber)
            )
        case "candidate":
            message = try .candidate(CallIceCandidate(
                sdp: container.decode(String.self, forKey: .candidate),
                sdpMid: container.decodeIfPresent(String.self, forKey: .sdpMid),
                sdpMLineIndex: container.decode(Int32.self, forKey: .sdpMLineIndex)
            ))
        case "camera": message = try .camera(Self.decodeCameras(from: container))
        case "hold": message = try Self.decodeHold(from: container)
        case "framing": message = try .framing(container.decodeIfPresent(CallCameraFraming.self, forKey: .framing))
        case "connection":
            message = try .connection(isWeak: container.decode(Bool.self, forKey: .isWeak))
        case "screen":
            message = try .screen(
                turn: container.decodeIfPresent(Int.self, forKey: .turn),
                sideways: Self.decodeSideways(from: container))
        case "both": message = try .bothCameras(turn: container.decodeIfPresent(Int.self, forKey: .turn))
        case "heart": message = .heart
        case "muted": message = try .muted(container.decode(Bool.self, forKey: .isOn))
        case "together":
            message = try .together(
                Self.decodeTogether(from: container), turn: container.decodeIfPresent(Int.self, forKey: .turn))
        case "sleep": message = try .sleep(Self.decodeSleep(from: container))
        case "rest": message = try Self.decodeRest(from: container)
        case "shown": message = try .shown(container.decode(CallShownSize.self, forKey: .size))
        case "thermal_cap": message = try .thermalCap(container.decode(Bool.self, forKey: .isOn))
        case "restart": message = .restart
        case "renegotiate": message = try .renegotiate(leanAudio: container.decode(Bool.self, forKey: .leanAudio))
        case "upload": message = try .upload(isWeak: container.decode(Bool.self, forKey: .isWeak))
        default:
            guard let capture = CallCapture(rawValue: type) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type, in: container, debugDescription: "Unknown call message \(type)")
            }
            message = .capture(capture)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(callID, forKey: .callID)
        try container.encode(devicesVersion, forKey: .devicesVersion)
        switch message {
        case let .offer(sdp, number):
            try container.encode("offer", forKey: .type)
            try container.encode(sdp, forKey: .sdp)
            try container.encode(number, forKey: .offerNumber)
        case let .answer(sdp, number):
            try container.encode("answer", forKey: .type)
            try container.encode(sdp, forKey: .sdp)
            try container.encode(number, forKey: .offerNumber)
        case let .candidate(candidate):
            try container.encode("candidate", forKey: .type)
            try container.encode(candidate.sdp, forKey: .candidate)
            try container.encodeIfPresent(candidate.sdpMid, forKey: .sdpMid)
            try container.encode(candidate.sdpMLineIndex, forKey: .sdpMLineIndex)
        case let .camera(sending):
            try Self.encode(sending, to: &container)
        case let .hold(isTurned, shapes):
            try Self.encode(isTurned: isTurned, shapes: shapes, to: &container)
        case let .framing(framing):
            try container.encode("framing", forKey: .type)
            try container.encodeIfPresent(framing, forKey: .framing)
        case let .connection(isWeak):
            try container.encode("connection", forKey: .type)
            try container.encode(isWeak, forKey: .isWeak)
        case let .screen(turn, sideways):
            try container.encode("screen", forKey: .type)
            try container.encodeIfPresent(turn, forKey: .turn)
            try container.encodeIfPresent(Self.sidewaysNames[sideways.turn], forKey: .sideways)
            if sideways.isFaces { try container.encode(true, forKey: .isFaces) }
        case let .bothCameras(turn):
            try container.encode("both", forKey: .type)
            try container.encodeIfPresent(turn, forKey: .turn)
        case let .capture(capture):
            try container.encode(capture.rawValue, forKey: .type)
        case .heart:
            try container.encode("heart", forKey: .type)
        case let .muted(isMuted):
            try container.encode("muted", forKey: .type)
            try container.encode(isMuted, forKey: .isOn)
        case let .together(together, turn):
            try container.encode("together", forKey: .type)
            try Self.encode(together, to: &container)
            try container.encodeIfPresent(turn, forKey: .turn)
        case let .sleep(wire):
            try Self.encode(wire, to: &container)
        case let .rest(rest, counter):
            try Self.encode(rest, counter: counter, to: &container)
        case let .shown(size):
            try container.encode("shown", forKey: .type)
            try container.encode(size, forKey: .size)
        case let .thermalCap(isCapped):
            try container.encode("thermal_cap", forKey: .type)
            try container.encode(isCapped, forKey: .isOn)
        case .restart:
            try container.encode("restart", forKey: .type)
        case let .renegotiate(leanAudio):
            try container.encode("renegotiate", forKey: .type)
            try container.encode(leanAudio, forKey: .leanAudio)
        case let .upload(isWeak):
            try container.encode("upload", forKey: .type)
            try container.encode(isWeak, forKey: .isWeak)
        }
    }
}

/// A `sleep` message: `{"type": "sleep", "on": true, "ends_in": 1800, "version": 3}`, where `ends_in`
/// is how many seconds the call has left on the sender's clock, left out without a timer. A version
/// or a time out of range is refused (`CallSleepWire`).
/// A `rest` message: `{"type": "rest", "rest": "resting", "counter": 4}`, with `"awake"` or
/// `"unknown"` for the other two.
nonisolated extension CallSignal {
    private static func decodeSleep(from container: KeyedDecodingContainer<CodingKeys>) throws -> CallSleepWire {
        guard let wire = try CallSleepWire(
            isOn: container.decode(Bool.self, forKey: .isOn),
            secondsLeft: container.decodeIfPresent(Int.self, forKey: .endsIn),
            version: container.decode(Int.self, forKey: .version)
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container, debugDescription: "Sleep version or time out of range")
        }
        return wire
    }

    private static func encode(_ wire: CallSleepWire, to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encode("sleep", forKey: .type)
        try container.encode(wire.isOn, forKey: .isOn)
        try container.encodeIfPresent(wire.secondsLeft, forKey: .endsIn)
        try container.encode(wire.version, forKey: .version)
    }

    private static func encode(
        _ rest: CallRest, counter: Int, to container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        try container.encode("rest", forKey: .type)
        try container.encode(rest.rawValue, forKey: .rest)
        try container.encode(counter, forKey: .counter)
    }

    private static func decodeRest(from container: KeyedDecodingContainer<CodingKeys>) throws -> Message {
        guard let rest = try CallRest(rawValue: container.decode(String.self, forKey: .rest)) else {
            throw DecodingError.dataCorruptedError(forKey: .rest, in: container, debugDescription: "Unknown rest")
        }
        return try .rest(rest, counter: container.decode(Int.self, forKey: .counter))
    }

    private static let sidewaysNames: [CallTurn: String] = [.left: "left", .right: "right"]

    private static func decodeSideways(from container: KeyedDecodingContainer<CodingKeys>) throws -> CallShareSideways {
        let isFaces = try container.decodeIfPresent(Bool.self, forKey: .isFaces) ?? false
        let name = try container.decodeIfPresent(String.self, forKey: .sideways)
        guard let turn = name == nil ? CallTurn.none : sidewaysNames.first(where: { $0.value == name })?.key else {
            throw DecodingError.dataCorruptedError(
                forKey: .sideways, in: container, debugDescription: "Unknown sideways")
        }
        return CallShareSideways(turn: turn, isFaces: isFaces)
    }

    private static func decodeHold(from container: KeyedDecodingContainer<CodingKeys>) throws -> Message {
        try .hold(
            isTurned: container.decode(Bool.self, forKey: .isTurned),
            shapes: CallScreenShapes(
                strip: container.decode(CGFloat.self, forKey: .strip),
                screen: container.decodeIfPresent(CGFloat.self, forKey: .screen)))
    }

    private static func encode(
        isTurned: Bool, shapes: CallScreenShapes, to container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        try container.encode("hold", forKey: .type)
        try container.encode(isTurned, forKey: .isTurned)
        try container.encode(shapes.strip, forKey: .strip)
        try container.encodeIfPresent(shapes.screen, forKey: .screen)
    }

    private static func decodeCameras(from container: KeyedDecodingContainer<CodingKeys>) throws -> CallCameraSending {
        try CallCameraSending(
            states: CallByLane(
                first: container.decode(CallCameraState.self, forKey: .firstCamera),
                second: container.decode(CallCameraState.self, forKey: .secondCamera)),
            main: container.decode(CallCameraLane.self, forKey: .mainCamera),
            anyShape: container.decodeIfPresent(CallCameraLane.self, forKey: .anyShape))
    }

    private static func encode(
        _ sending: CallCameraSending, to container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        try container.encode("camera", forKey: .type)
        try container.encode(sending.states.first, forKey: .firstCamera)
        try container.encode(sending.states.second, forKey: .secondCamera)
        try container.encode(sending.main, forKey: .mainCamera)
        try container.encodeIfPresent(sending.anyShape, forKey: .anyShape)
    }
}

/// A `shown` message: `{"type": "shown", "size": "small"}`, or `"large"`.
nonisolated extension CallShownSize: Codable {}

/// Sent as `"off"`, `"starting"`, `"on"` or `"paused"`.
nonisolated extension CallCameraState: Codable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        switch try container.decode(String.self) {
        case "off": self = .off
        case "starting": self = .starting
        case "on": self = .on
        case "paused": self = .paused
        case let other:
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown camera state \(other)")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .off: try container.encode("off")
        case .starting: try container.encode("starting")
        case .on: try container.encode("on")
        case .paused: try container.encode("paused")
        }
    }
}

/// The call's room on the relay. It carries the setup messages and says when the partner's
/// phone is in the room, which is when the caller sends its offer.
@MainActor
final class CallRelay {
    /// The relay reconnects fast during a call, because the call ends after 60 seconds without one.
    private static let maxBackoff: Duration = .seconds(2)

    var onSignal: ((CallSignal.Message, _ devicesVersion: Int) -> Void)?
    /// Goes on every message this phone sends (`CallSignal.devicesVersion`).
    var devicesVersion: Int
    /// The partner's phone joined the room, or this phone joined a room the partner was in.
    var onPartnerPresent: (() -> Void)?
    /// The partner's last phone left the room, or this phone's own socket dropped, so nothing the
    /// partner's phone says arrives for now.
    var onPartnerAbsent: (() -> Void)?

    let callID: UUID
    private let connection: WidgetLiveConnection
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var partnerSockets = 0 {
        didSet {
            if oldValue > 0, partnerSockets == 0 {
                onPartnerAbsent?()
            }
        }
    }

    init(callID: UUID, devicesVersion: Int, backend: CallBackend, initialTicket: WidgetLiveTicket? = nil) {
        self.callID = callID
        self.devicesVersion = devicesVersion
        // The ticket names the call's room, so the connection's id is the call's.
        connection = WidgetLiveConnection(
            coupleID: callID,
            ticketProvider: { callID in try await backend.liveTicket(callID: callID) },
            initialTicket: initialTicket,
            maxBackoff: Self.maxBackoff,
            keepAlive: .call
        )
        connection.onMessage = { [weak self] message in
            self?.receivePresence(message)
        }
        connection.onCallData = { [weak self] data in
            self?.receiveCall(data)
        }
        connection.onDisconnect = { [weak self] in
            self?.partnerSockets = 0
        }
    }

    var isPartnerPresent: Bool {
        partnerSockets > 0
    }

    /// This phone's round trip to the relay (`WidgetLiveConnection.roundTrip`).
    var roundTripSeconds: Double? {
        connection.roundTrip.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 }
    }

    func start() {
        connection.start()
    }

    func stop() {
        connection.stop()
        partnerSockets = 0
    }

    /// Drops the socket and connects again at once, such as after the phone changed networks.
    func reconnectNow() {
        partnerSockets = 0
        connection.reconnectNow()
    }

    func send(_ message: CallSignal.Message) {
        let envelope = CallLiveEnvelope(
            call: CallSignal(callID: callID, devicesVersion: devicesVersion, message: message))
        guard let data = try? encoder.encode(envelope) else {
            return
        }
        connection.send(callData: data)
    }

    private func receivePresence(_ message: WidgetLiveMessage) {
        switch message.type {
        case .welcome:
            partnerSockets = message.peers ?? 0
        case .joined:
            partnerSockets += 1
        case .left:
            partnerSockets = max(0, partnerSockets - 1)
            return
        default:
            return
        }
        if isPartnerPresent {
            onPartnerPresent?()
        }
    }

    private func receiveCall(_ data: Data) {
        guard let envelope = try? decoder.decode(CallLiveEnvelope.self, from: data),
              envelope.call.callID == callID
        else {
            return
        }
        onSignal?(envelope.call.message, envelope.call.devicesVersion)
    }
}
