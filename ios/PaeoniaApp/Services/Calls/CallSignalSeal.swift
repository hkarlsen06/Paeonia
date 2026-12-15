import Foundation

/// How a call message travels: `{"call": {"call_id": "…", "sealed": "p1.…"}}`. The relay and the server
/// see which call it belongs to and nothing else. The sealed text holds the whole `CallSignal`, session
/// descriptions with their DTLS fingerprints and candidates included, signed by the sender's approved
/// device, so neither can read the setup or put itself between the phones.
nonisolated struct CallSealedEnvelope: Codable, Sendable {
    nonisolated struct Call: Codable, Sendable {
        let callID: UUID
        let sealed: String

        enum CodingKeys: String, CodingKey {
            case callID = "call_id"
            case sealed
        }
    }

    let call: Call
}

/// The partner's offer that an answer takes: the device and session that sent it, its number and its DTLS
/// fingerprint. The caller applies only an answer that names its own current offer, so an answer can't be
/// moved onto another offer or another of the caller's devices.
nonisolated struct CallOfferReference: Codable, Equatable, Sendable {
    let device: UUID
    let session: UUID
    let number: Int
    let fingerprint: String
}

/// What the sealed text holds.
nonisolated struct CallSealedSignal: Codable, Sendable {
    nonisolated enum Role: String, Codable, Sendable {
        case offerer
        case answerer
    }

    let role: Role
    /// The sender's clock in milliseconds since 1970.
    let sentAt: Int64
    /// Only on an answer.
    let replyTo: CallOfferReference?
    let signal: CallSignal

    enum CodingKeys: String, CodingKey {
        case role
        case sentAt = "sent_at"
        case replyTo = "reply_to"
        case signal
    }
}

/// Seals this phone's call messages for the partner's approved devices, and opens only what one of them
/// sent for this call from the other role. Nothing reaches the call before it opens here, so no session
/// description or candidate is used before its sender's device is verified. There is no plaintext path.
///
/// Each message's binding names the call and the sender's session and sequence number. A session is one
/// `CallRelay`, and a new start of the app makes a new one. A message whose sequence number is not above
/// the newest from its session, or from a session the same device replaced, is a replay. The partner's
/// device is pinned at its `devicesVersion`: an older version is the device the call moved away from, and
/// another device at the same version is refused.
nonisolated struct CallSignalSeal {
    nonisolated enum Refusal: Error, Equatable {
        case notThisCall
        case notThePartner
        case fromThisDevice
        case sameRole
        case outOfTime
        case movedAway
        case otherDevice
        case replayed
        case noFingerprint
        case answersNoOffer
    }

    static let kind = "call_signal"
    /// How far a message's send time may be from this phone's clock. Each message travels live and the relay
    /// keeps none, so this only bounds a replay into a new start of this app. Phones whose clocks are further
    /// apart than this can't connect.
    static let freshness: TimeInterval = 10 * 60
    /// How much older than the newest message from a device the first message of its next session may be.
    static let sessionOverlap: TimeInterval = 30
    private static let keptOffers = 8
    private static let keptRetiredSessions = 32

    let callID: UUID
    let role: CallSealedSignal.Role
    /// Names this phone's messages in this call.
    let session = UUID()
    private let encryption: PaeoniaEncryption
    private let now: @Sendable () -> Date
    private var sequence = 0
    /// The fingerprint of each offer this phone sent, by number.
    private var sentOffers: [Int: String] = [:]
    /// The partner's offers this phone opened, by number, which its answer names.
    private var openedOffers: [Int: CallOfferReference] = [:]
    /// The partner's device at its newest `devicesVersion`.
    private var pinned: (version: Int, device: UUID)?
    private var heard: [UUID: Heard] = [:]

    private struct Heard {
        var session: UUID
        var sequence: Int
        var newest: Int64
        var retired: [UUID] = []
    }

    init(
        callID: UUID,
        role: CallSealedSignal.Role,
        encryption: PaeoniaEncryption,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.callID = callID
        self.role = role
        self.encryption = encryption
        self.now = now
    }

    /// The relay message for `signal`, freshly sealed. Throws when this phone has no verified partner or
    /// its keys are locked, and for an answer to an offer it never opened.
    mutating func seal(_ signal: CallSignal) throws -> Data {
        try prepare(signal).seal()
    }

    /// A message with its place in the call taken, ready to seal off the main actor.
    nonisolated struct Prepared: Sendable {
        let callID: UUID
        let binding: ContentBinding
        let payload: CallSealedSignal
        let encryption: PaeoniaEncryption

        /// The relay message. Throws when this phone has no verified partner or its keys are locked.
        func seal() throws -> Data {
            let encoder = JSONEncoder()
            let sealed = try encryption.sealEphemeral(encoder.encode(payload), for: binding)
            return try encoder.encode(CallSealedEnvelope(call: .init(callID: callID, sealed: sealed)))
        }
    }

    /// Takes `signal`'s sequence number and notes an offer's fingerprint, in the order the messages go out.
    /// Throws for an offer or answer without a fingerprint, and for an answer to an offer this phone never
    /// opened.
    mutating func prepare(_ signal: CallSignal) throws -> Prepared {
        var replyTo: CallOfferReference?
        switch signal.message {
        case let .offer(sdp, number):
            guard let fingerprint = CallSDP.fingerprint(in: sdp) else { throw Refusal.noFingerprint }
            sentOffers[number] = String(fingerprint)
            Self.trim(&sentOffers)
        case let .answer(sdp, number):
            guard CallSDP.fingerprint(in: sdp) != nil else { throw Refusal.noFingerprint }
            guard let offer = openedOffers[number] else { throw Refusal.answersNoOffer }
            replyTo = offer
        default:
            break
        }
        sequence += 1
        let payload = CallSealedSignal(role: role, sentAt: Self.milliseconds(now()), replyTo: replyTo, signal: signal)
        return Prepared(
            callID: callID, binding: Self.binding(callID: callID, session: session, sequence: sequence),
            payload: payload, encryption: encryption)
    }

    /// The partner's signal in `data`, once its sender is verified and every check passes. A refused message
    /// changes nothing here.
    mutating func open(_ data: Data) throws -> CallSignal {
        try admit(verifier.verify(data))
    }

    /// Checks the partner's messages without this seal's state, so the signature and decryption run off the
    /// main actor. Pass what it opens to `admit`, in the order the messages arrived.
    var verifier: Verifier {
        Verifier(callID: callID, role: role, encryption: encryption, now: now)
    }

    /// The signal of a message `verifier` opened, unless it is a replay, comes from a device the call moved
    /// away from or answers no current offer of this phone. A refused message changes nothing here.
    mutating func admit(_ opened: Opened) throws -> CallSignal {
        try encryption.requireLiveSender(opened.device, for: opened.recipient)
        let signal = opened.payload.signal
        if let pinned {
            guard signal.devicesVersion >= pinned.version else { throw Refusal.movedAway }
            guard signal.devicesVersion > pinned.version || opened.device == pinned.device else {
                throw Refusal.otherDevice
            }
        }
        let heardNow = try Self.hear(
            heard[opened.device], session: opened.session, sequence: opened.sequence, sentAt: opened.payload.sentAt)
        let offer = try negotiation(opened)

        heard[opened.device] = heardNow
        pinned = (signal.devicesVersion, opened.device)
        if let offer {
            openedOffers[offer.number] = offer
            Self.trim(&openedOffers)
        }
        return signal
    }

    /// A message whose sender, call, role and time checked out, before the checks that need this seal's state.
    nonisolated struct Opened: Sendable {
        let device: UUID
        let recipient: EncryptionIdentity
        let session: UUID
        let sequence: Int
        let payload: CallSealedSignal
    }

    nonisolated struct Verifier: Sendable {
        let callID: UUID
        let role: CallSealedSignal.Role
        let encryption: PaeoniaEncryption
        let now: @Sendable () -> Date

        /// The payload, once it opened as the partner's for this call from the other role, sent within
        /// `freshness`.
        func verify(_ data: Data) throws -> Opened {
            let decoder = JSONDecoder()
            let envelope = try decoder.decode(CallSealedEnvelope.self, from: data).call
            guard envelope.callID == callID else { throw Refusal.notThisCall }
            let identity = try encryption.requireIdentity()
            let header = try encryption.inspect(envelope.sealed)
            guard let partnerID = identity.partnerID, header.author == partnerID else { throw Refusal.notThePartner }
            guard header.couple == identity.coupleID, let epoch = identity.epochID, header.epoch == epoch else {
                throw ContentProtectionError.revoked
            }
            guard header.device != identity.deviceID else { throw Refusal.fromThisDevice }
            guard header.binding.kind == CallSignalSeal.kind, header.binding.audience == .shared,
                  case let (session, sequence)? = CallSignalSeal.revision(header.binding.revision)
            else { throw Refusal.notThisCall }
            let binding = CallSignalSeal.binding(callID: callID, session: session, sequence: sequence)
            guard header.binding == binding else { throw Refusal.notThisCall }
            let payload = try decoder.decode(
                CallSealedSignal.self, from: encryption.open(envelope.sealed, for: binding, author: partnerID))
            try validate(payload)
            return Opened(
                device: header.device, recipient: identity, session: session, sequence: sequence,
                payload: payload)
        }

        private func validate(_ payload: CallSealedSignal) throws {
            guard payload.signal.callID == callID else { throw Refusal.notThisCall }
            guard payload.role != role else { throw Refusal.sameRole }
            let sentAt = Date(timeIntervalSince1970: Double(payload.sentAt) / 1_000)
            guard abs(sentAt.timeIntervalSince(now())) <= CallSignalSeal.freshness else { throw Refusal.outOfTime }
        }
    }

    /// The offer an answer from this phone will name, or a refusal for an answer that names no current offer of
    /// this phone's session.
    private func negotiation(_ opened: Opened) throws -> CallOfferReference? {
        switch opened.payload.signal.message {
        case let .offer(sdp, number):
            guard let fingerprint = CallSDP.fingerprint(in: sdp) else { throw Refusal.noFingerprint }
            return CallOfferReference(
                device: opened.device, session: opened.session, number: number, fingerprint: String(fingerprint))
        case let .answer(sdp, number):
            guard CallSDP.fingerprint(in: sdp) != nil else { throw Refusal.noFingerprint }
            guard let fingerprint = sentOffers[number], opened.payload.replyTo == CallOfferReference(
                device: opened.recipient.deviceID, session: session, number: number, fingerprint: fingerprint)
            else { throw Refusal.answersNoOffer }
            return nil
        default:
            return nil
        }
    }

    private static func binding(callID: UUID, session: UUID, sequence: Int) -> ContentBinding {
        ContentBinding(kind, object: callID.uuidString, revision: "\(session.uuidString):\(sequence)")
    }

    /// The device's replay state after a message, or a refusal for a replay.
    private static func hear(_ heard: Heard?, session: UUID, sequence: Int, sentAt: Int64) throws -> Heard {
        guard var heard else { return Heard(session: session, sequence: sequence, newest: sentAt) }
        if session == heard.session {
            guard sequence > heard.sequence else { throw Refusal.replayed }
        } else {
            guard !heard.retired.contains(session),
                  sentAt >= heard.newest - Int64(sessionOverlap * 1_000)
            else { throw Refusal.replayed }
            heard.retired = Array((heard.retired + [heard.session]).suffix(keptRetiredSessions))
            heard.session = session
        }
        heard.sequence = sequence
        heard.newest = max(heard.newest, sentAt)
        return heard
    }

    private static func revision(_ revision: String) -> (UUID, Int)? {
        let parts = revision.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let session = UUID(uuidString: String(parts[0])),
              let sequence = Int(parts[1]), sequence > 0
        else { return nil }
        return (session, sequence)
    }

    private static func trim<Value>(_ byNumber: inout [Int: Value]) {
        guard byNumber.count > keptOffers else { return }
        for number in byNumber.keys.sorted().dropLast(keptOffers) {
            byNumber[number] = nil
        }
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }
}
