import Foundation

/// The couple's live call, from `calls:get_live_call`. The server keeps a row only while the call
/// rings or runs.
nonisolated struct LiveCall: Decodable, Equatable, Sendable {
    enum State: String, Decodable, Sendable {
        case ringing
        case active
    }

    let callID: UUID
    let callerUserID: UUID
    let calleeUserID: UUID
    let state: State
    /// The caller started it as a video call.
    let isVideo: Bool
    /// The device (`p_device_id`) the caller is in the call on. It moves when they start the call
    /// again on another device, or after the app closed.
    let callerDeviceID: UUID
    /// The device the callee answered on, once they have. It moves like `callerDeviceID`.
    let calleeDeviceID: UUID?
    /// Goes up each time either device changes, so a newer row tells from an older one.
    let devicesVersion: Int
    let ringExpiresAt: Date

    enum CodingKeys: String, CodingKey {
        case callID = "call_id"
        case callerUserID = "caller_user_id"
        case calleeUserID = "callee_user_id"
        case state
        case isVideo = "is_video"
        case callerDeviceID = "caller_device_id"
        case calleeDeviceID = "callee_device_id"
        case devicesVersion = "devices_version"
        case ringExpiresAt = "ring_expires_at"
    }
}

/// What `calls:start_call` did.
nonisolated struct StartedCall: Decodable, Equatable, Sendable {
    nonisolated enum Outcome: Equatable, Sendable {
        /// The call rings the partner: a new call, or this person's ringing call, moved to this device.
        case ringing
        /// The partner's call was ringing, so the server answered it on this device instead.
        case answered
        /// The couple's running call moved to this device, after the app closed during it or
        /// from another of this person's devices. `since` is when it was answered.
        case rejoined(asCaller: Bool, since: Date)
    }

    let callID: UUID
    let outcome: Outcome
    /// The row's `devicesVersion` with this device in the call.
    let devicesVersion: Int

    init(callID: UUID, outcome: Outcome, devicesVersion: Int) {
        self.callID = callID
        self.outcome = outcome
        self.devicesVersion = devicesVersion
    }

    private enum CodingKeys: String, CodingKey {
        case callID = "call_id"
        case outcome
        case devicesVersion = "devices_version"
        case isCaller = "is_caller"
        case answeredAt = "answered_at"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        callID = try container.decode(UUID.self, forKey: .callID)
        devicesVersion = try container.decode(Int.self, forKey: .devicesVersion)
        let outcome = try container.decode(String.self, forKey: .outcome)
        switch outcome {
        case "ringing":
            self.outcome = .ringing
        case "answered":
            self.outcome = .answered
        case "rejoined":
            self.outcome = try .rejoined(
                asCaller: container.decode(Bool.self, forKey: .isCaller),
                since: container.decode(Date.self, forKey: .answeredAt)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .outcome, in: container, debugDescription: "Unknown start outcome \(outcome)"
            )
        }
    }
}

private nonisolated struct AnsweredCall: Decodable, Sendable {
    let devicesVersion: Int

    enum CodingKeys: String, CodingKey {
        case devicesVersion = "devices_version"
    }
}

/// What `calls:decline_call` did with the reply sent with a decline.
nonisolated struct DeclinedCallReply: Decodable, Equatable, Sendable {
    /// The reply's message in the couple chat. Nil when the server refused the reply because the
    /// couple's access has lapsed.
    let replyMessageID: UUID?
    let threadID: UUID
    /// An earlier attempt committed, but the original reply is no longer visible.
    var unavailable: Bool?

    enum CodingKeys: String, CodingKey {
        case replyMessageID = "reply_message_id"
        case threadID = "thread_id"
        case unavailable
    }
}

nonisolated struct DeclineCallReplyRequest: Encodable {
    let callID: UUID
    let reply: String
    let operation: SyncClientOperation

    enum CodingKeys: String, CodingKey {
        case callID = "p_call_id"
        case reply = "p_reply"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(callID, forKey: .callID)
        try fields.encode(reply, forKey: .reply)
        try ClientOperationFields(operation).encode(to: encoder)
    }
}

/// The STUN and TURN servers for one call, from `calls:get_call_ice_servers`.
nonisolated struct CallIceServers: Decodable, Sendable {
    nonisolated struct Server: Decodable, Sendable {
        let urls: [String]
        let username: String?
        let credential: String?

        enum CodingKeys: String, CodingKey {
            case urls
            case username
            case credential
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // WebRTC's own format allows one URL or a list.
            if let single = try? container.decode(String.self, forKey: .urls) {
                urls = [single]
            } else {
                urls = try container.decode([String].self, forKey: .urls)
            }
            username = try container.decodeIfPresent(String.self, forKey: .username)
            credential = try container.decodeIfPresent(String.self, forKey: .credential)
        }
    }

    let iceServers: [Server]
    /// Media may only go through TURN, so the partner never sees this phone's address.
    let relayOnly: Bool

    enum CodingKeys: String, CodingKey {
        case iceServers = "ice_servers"
        case relayOnly = "relay_only"
    }

    /// Whether they can carry a call at all, which a STUN server can't.
    var hasRelay: Bool {
        iceServers.contains { server in
            server.credential != nil && server.urls.contains { $0.lowercased().hasPrefix("turn") }
        }
    }

    var throughRelayOnly: CallIceServers { CallIceServers(iceServers: iceServers, relayOnly: true) }
}

/// The server functions a call uses (`backend/convex/calls.ts`).
nonisolated struct CallBackend: Sendable {
    static let notRingingCode = "P0002"
    /// Too many calls started in a short time (`callRing` and `callJoin` in `lib/rateLimits.ts`).
    static let tooManyCallsCode = "53300"
    /// No relay for a person who must relay, because Cloudflare failed or the call used up its relay
    /// credentials (`get_call_ice_servers`).
    static let relayUnavailableCode = "P0003"

    private func client() throws -> PaeoniaConvexClient {
        try PaeoniaConvexClientProvider.shared.client()
    }

    func startCall(callID: UUID, deviceID: UUID, video: Bool) async throws -> StartedCall {
        try await client().mutation(
            "calls:start_call",
            args: StartCallArgs(callID: callID.uuidString, deviceID: deviceID.uuidString, video: video)
        )
    }

    /// The couple the person is in now, or nil without one. No call function names it, and this one is the
    /// server's smallest answer that does.
    func currentCoupleID() async throws -> UUID? {
        let current: OwnLocationSharing? = try await client().query("location:get_own_location_sharing")
        return current?.coupleID
    }

    /// Returns the row's `devicesVersion` with this device in the call.
    func answerCall(callID: UUID, deviceID: UUID) async throws -> Int {
        let answered: AnsweredCall = try await client().mutation(
            "calls:answer_call",
            args: ["p_call_id": callID.uuidString, "p_device_id": deviceID.uuidString]
        )
        return answered.devicesVersion
    }

    /// Stops the ring. `couldNotAnswer` says this phone rang but could not take the call, which the
    /// caller is told instead of no answer.
    func declineCall(callID: UUID, couldNotAnswer: Bool = false) async throws {
        try await client().mutation(
            "calls:decline_call",
            args: DeclineArgs(callID: callID.uuidString, couldNotAnswer: couldNotAnswer ? true : nil))
    }

    private nonisolated struct DeclineArgs: Encodable {
        let callID: String
        let couldNotAnswer: Bool?

        enum CodingKeys: String, CodingKey {
            case callID = "p_call_id"
            case couldNotAnswer = "p_could_not_answer"
        }
    }

    /// Declines with a reply that the server writes in the couple chat, under the operation's id as the
    /// message's id, so sending the same decline again writes nothing more. The server still
    /// writes the reply when the call no longer rings.
    func declineCall(callID: UUID, reply: String, operation: SyncClientOperation) async throws -> DeclinedCallReply {
        try await client().mutation(
            "calls:decline_call",
            args: DeclineCallReplyRequest(callID: callID, reply: reply, operation: operation)
        )
    }

    /// The server ignores it from a device the call moved away from. `asleep` says the call ended
    /// by itself in sleep mode, so its row in the chat says it ended while they slept.
    func endCall(callID: UUID, deviceID: UUID, asleep: Bool = false) async throws {
        try await client().mutation(
            "calls:end_call",
            args: EndCallArgs(
                callID: callID.uuidString, deviceID: deviceID.uuidString, asleep: asleep ? true : nil)
        )
    }

    func heartbeat(callID: UUID) async throws {
        try await client().mutation("calls:call_heartbeat", args: ["p_call_id": callID.uuidString])
    }

    /// `calls:get_live_call` read once, over a request that opens on the phone's current network.
    func liveCall() async throws -> LiveCall? {
        try await client().query("calls:get_live_call")
    }

    /// The callee's phone showed the ring (`calls:ring_reached`), so the server does not end the
    /// call as unreachable. Fire and forget: a failure only means the ring may end early.
    func ringReached(callID: UUID, deviceID: UUID) async {
        try? await client().mutation(
            "calls:ring_reached",
            args: ["p_call_id": callID.uuidString, "p_device_id": deviceID.uuidString]
        )
    }

    /// How a ring that stopped on this phone ended (`calls:get_ring_outcome`). The server refuses
    /// when the call left no row in the chat.
    func ringOutcome(callID: UUID) async throws -> RingOutcome {
        let result: RingOutcomeResult = try await client().query(
            "calls:get_ring_outcome",
            args: ["p_call_id": callID.uuidString]
        )
        return result.outcome
    }

    func partnerTimeZoneID() async throws -> String? {
        let context: CallContext = try await client().query("calls:get_call_context")
        return context.partnerTimeZoneID
    }

    /// The partner's time zone now and whenever it, or whether they share it, changes. Nil
    /// hides it, as when they stop sharing their location.
    nonisolated func partnerTimeZoneUpdates() -> AsyncStream<String?> {
        ScreenLiveUpdates.values("calls:get_call_context", as: CallContext.self) { $0.partnerTimeZoneID }
    }

    func liveTicket(callID: UUID) async throws -> WidgetLiveTicket? {
        try await client().mutation(
            "calls:create_call_live_ticket",
            args: ["p_call_id": callID.uuidString]
        )
    }

    func reportQuality(callID: UUID, report: CallQualityReport) async throws {
        try await client().mutation(
            "calls:report_call_quality",
            args: QualityArgs(callID: callID.uuidString, report: report)
        )
    }

    func iceServers(callID: UUID) async throws -> CallIceServers {
        try await client().action(
            "calls:get_call_ice_servers",
            args: ["p_call_id": callID.uuidString]
        )
    }

    /// Every result of `calls:get_live_call`, on the live connection the feeds share.
    @MainActor
    func liveCalls() -> AsyncStream<LiveResult<LiveCall?>> {
        LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
            .subscribe("calls:get_live_call", as: LiveCall?.self)
    }

    private nonisolated struct StartCallArgs: Encodable {
        let callID: String
        let deviceID: String
        let video: Bool

        enum CodingKeys: String, CodingKey {
            case callID = "p_call_id"
            case deviceID = "p_device_id"
            case video = "p_video"
        }
    }

    private nonisolated struct EndCallArgs: Encodable {
        let callID: String
        let deviceID: String
        /// Left out unless true.
        let asleep: Bool?

        enum CodingKeys: String, CodingKey {
            case callID = "p_call_id"
            case deviceID = "p_device_id"
            case asleep = "p_asleep"
        }
    }

    private nonisolated struct QualityArgs: Encodable {
        let callID: String
        let report: CallQualityReport

        enum CodingKeys: String, CodingKey {
            case callID = "p_call_id"
            case report = "p_report"
        }
    }

    /// How an incoming ring ended, as the server tells the person called.
    nonisolated enum RingOutcome: String, Decodable, Sendable {
        /// They declined it on another of their devices.
        case declinedElsewhere = "declined_elsewhere"
        /// Nobody answered: the caller gave up, the ring ran out, or the call ended another way.
        case missed
        /// Only the caller hears it: no phone of the partner's could ring.
        case unreachable
        /// Only the caller hears it: a phone of the partner's rang but could not take the call.
        case couldNotAnswer = "could_not_answer"
    }

    private nonisolated struct RingOutcomeResult: Decodable {
        let outcome: RingOutcome
    }

    private nonisolated struct CallContext: Decodable {
        let partnerTimeZoneID: String?

        enum CodingKeys: String, CodingKey {
            case partnerTimeZoneID = "partner_time_zone_id"
        }
    }
}

nonisolated extension CallBackend {
    /// The server answered with an error, rather than the request failing on the way. With `code`,
    /// only that error.
    static func isServerError(_ error: any Error, code: String? = nil) -> Bool {
        guard case let .server(errorCode, _)? = error as? PaeoniaConvexError else {
            return false
        }
        return code == nil || errorCode == code
    }
}

nonisolated extension CallFailure {
    /// What a failed server call means for the call, per `PaeoniaFailure`.
    init(_ error: any Error) {
        if CallBackend.isServerError(error, code: CallBackend.tooManyCallsCode) {
            self = .tooManyCalls
        } else if CallBackend.isServerError(error, code: CallBackend.relayUnavailableCode) {
            self = .relayUnavailable
        } else {
            self = PaeoniaFailure(error) == .offline ? .offline : .other
        }
    }
}

/// A random id for this install of the app, sent as `p_device_id` so the server records which of a
/// person's devices is in the call.
nonisolated enum CallDeviceID {
    private static let key = "paeonia.calls.deviceID"

    static let current: UUID = {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) {
            return stored
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: key)
        return id
    }()
}
