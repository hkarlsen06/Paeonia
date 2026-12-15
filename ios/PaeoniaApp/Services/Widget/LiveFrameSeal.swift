import Foundation
import OSLog

/// The relay room a live connection joins, which every frame it seals names.
nonisolated enum LiveRelayRoom: Sendable, Equatable {
    /// The couple's widget canvas room, on the Us tab and the canvas.
    case canvas
    case game(GameKind)
    case presence
    /// A call's room. `CallSignalSeal` seals its frames, so the connection sends them as they are.
    case call

    /// The binding's object, the room's channel on the relay (`admitsFrame` in relay/src/sealed.ts).
    var object: String {
        switch self {
        case .canvas: "canvas"
        case let .game(kind): kind.relayChannel
        case .presence: "presence"
        case .call: "call"
        }
    }
}

/// What a live frame holds once sealed.
nonisolated struct LiveSealedFrame: Codable, Sendable {
    /// The sender's clock in milliseconds since 1970.
    let sentAt: Int64
    /// The drawing, game or presence message, as the JSON text the room carried before encryption.
    let frame: String

    enum CodingKeys: String, CodingKey {
        case sentAt = "sent_at"
        case frame
    }
}

/// Seals every drawing, game and presence frame this phone sends through the relay, and opens only frames
/// the partner's approved device sealed for this couple, the current epoch and this room. There is no
/// plaintext path: a phone without verified keys sends nothing, and a readable frame from the partner is
/// dropped. The relay forwards only sealed frames for an encrypted ticket (relay/src/sealed.ts), so it sees
/// the room, the sender, the time and the size, and nothing of what was drawn, played or where in the app
/// someone is.
///
/// Each frame's binding is `live_frame`, the room, and `<session>:<sequence>`. A session is one connection
/// object, so reconnects keep counting. The partner may have several sessions at once (the Us tab and the
/// canvas), so each session keeps its own newest sequence, and a frame not above it is a replay. A session
/// this side forgot, or never saw, passes only if it was sent after every frame of the sessions it forgot,
/// and within `freshness` of this phone's clock. That bounds a replay by the relay to frames from the last
/// two minutes into a connection that never heard them.
nonisolated struct LiveFrameSeal {
    nonisolated enum Refusal: Error, Equatable {
        case notThisRoom
        case notThePartner
        case staleEpoch
        case outOfTime
        case replayed
        case tooLarge
    }

    static let kind = "live_frame"
    /// The largest frame this phone seals or opens, the cap the relay had before encryption. A whole
    /// canvas of 2 MiB is about 2.7 MiB of JSON. Sealed, it stays within the relay's `MAX_MESSAGE_BYTES`.
    static let maxFrameBytes = 3 * 1_048_576
    /// The largest sealed text: base64 of the frame and its time, plus the header, wraps and signature.
    static let maxSealedBytes = 4 * 1_048_576 + 65_536
    /// How far a frame's send time may be from this phone's clock. Frames arrive within moments, so this
    /// only bounds a replay. Phones whose clocks are further apart than this draw and play without the live
    /// layer until their clocks agree; saved drawings and moves still sync.
    static let freshness: TimeInterval = 2 * 60
    private static let keptSessions = 64

    let room: LiveRelayRoom
    /// Names this connection's frames.
    let session = UUID()
    private let encryption: PaeoniaEncryption
    private let now: @Sendable () -> Date
    private var sequence = 0
    private var heard: [UUID: Heard] = [:]
    /// The newest send time of the sessions this side forgot. Every frame they sent is at or before it.
    private var forgottenUntil = Int64.min

    private struct Heard {
        let device: UUID
        var sequence: Int
        var newest: Int64
    }

    /// A frame whose signature, keys and binding checked out, before the replay check (`admit`).
    nonisolated struct Opened: Sendable {
        let recipient: EncryptionIdentity
        let device: UUID
        let session: UUID
        let sequence: Int
        let sentAt: Int64
        let frame: String
    }

    init(room: LiveRelayRoom, encryption: PaeoniaEncryption, now: @escaping @Sendable () -> Date = Date.init) {
        self.room = room
        self.encryption = encryption
        self.now = now
    }

    /// The binding and send time of one frame this connection sends.
    nonisolated struct Slot: Sendable {
        let binding: ContentBinding
        let sentAt: Int64
    }

    /// The next frame's slot. Taking slots in order is all that must happen in order, so the sealing itself
    /// (`seal(_:in:encryption:)`) can run off the main actor. A slot that is never sealed leaves a gap in the
    /// sequence, which the partner takes.
    mutating func nextSlot() -> Slot {
        sequence += 1
        return Slot(
            binding: Self.binding(room: room, session: session, sequence: sequence), sentAt: Self.milliseconds(now()))
    }

    /// `frame`, freshly sealed for the partner. Throws while this phone has no verified partner, its keys are
    /// locked, or the frame is too large.
    mutating func seal(_ frame: String) throws -> String {
        try Self.seal(frame, in: nextSlot(), encryption: encryption)
    }

    /// `frame`, sealed for the partner in `slot`. Also throws when JSON escaping grew the sealed text past what
    /// the relay forwards, which would drop it unread.
    static func seal(_ frame: String, in slot: Slot, encryption: PaeoniaEncryption) throws -> String {
        guard frame.utf8.count <= maxFrameBytes else { throw Refusal.tooLarge }
        let payload = LiveSealedFrame(sentAt: slot.sentAt, frame: frame)
        let sealed = try encryption.sealEphemeral(JSONEncoder().encode(payload), for: slot.binding)
        guard sealed.utf8.count <= maxSealedBytes else { throw Refusal.tooLarge }
        return sealed
    }

    /// The partner's frame in `text`, once its device, couple, epoch, room and signature check out. Pure, so
    /// a whole canvas opens off the main actor. Pass the result to `admit`.
    static func open(
        _ text: String,
        room: LiveRelayRoom,
        encryption: PaeoniaEncryption,
        now: Date = .now
    ) throws -> Opened {
        guard text.utf8.count <= maxSealedBytes else { throw Refusal.tooLarge }
        let identity = try encryption.requireIdentity()
        let header = try encryption.inspect(text)
        guard let partnerID = identity.partnerID, header.author == partnerID else { throw Refusal.notThePartner }
        guard header.couple == identity.coupleID else { throw Refusal.notThePartner }
        guard let epoch = identity.epochID, header.epoch == epoch else { throw Refusal.staleEpoch }
        guard header.binding.kind == kind, header.binding.audience == .shared,
              header.binding.object == room.object,
              case let (session, sequence)? = revision(header.binding.revision)
        else { throw Refusal.notThisRoom }
        let binding = binding(room: room, session: session, sequence: sequence)
        guard header.binding == binding else { throw Refusal.notThisRoom }
        let payload = try JSONDecoder().decode(
            LiveSealedFrame.self, from: encryption.open(text, for: binding, author: partnerID))
        guard payload.frame.utf8.count <= maxFrameBytes else { throw Refusal.tooLarge }
        let sentAt = Date(timeIntervalSince1970: Double(payload.sentAt) / 1_000)
        guard abs(sentAt.timeIntervalSince(now)) <= freshness else { throw Refusal.outOfTime }
        return Opened(recipient: identity, device: header.device, session: session, sequence: sequence,
                      sentAt: payload.sentAt, frame: payload.frame)
    }

    /// The frame, unless it replays one this side already took or could have. A refused frame changes nothing.
    mutating func admit(_ opened: Opened) throws -> String {
        try encryption.requireLiveSender(opened.device, for: opened.recipient)
        if var known = heard[opened.session] {
            guard known.device == opened.device, opened.sequence > known.sequence else { throw Refusal.replayed }
            known.sequence = opened.sequence
            known.newest = max(known.newest, opened.sentAt)
            heard[opened.session] = known
            return opened.frame
        }
        guard opened.sentAt > forgottenUntil else { throw Refusal.replayed }
        heard[opened.session] = Heard(device: opened.device, sequence: opened.sequence, newest: opened.sentAt)
        if heard.count > Self.keptSessions, let oldest = heard.min(by: { $0.value.newest < $1.value.newest }) {
            heard[oldest.key] = nil
            forgottenUntil = max(forgottenUntil, oldest.value.newest)
        }
        return opened.frame
    }

    private static func binding(room: LiveRelayRoom, session: UUID, sequence: Int) -> ContentBinding {
        ContentBinding(kind, object: room.object, revision: "\(session.uuidString):\(sequence)")
    }

    private static func revision(_ revision: String) -> (UUID, Int)? {
        let parts = revision.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let session = UUID(uuidString: String(parts[0])),
              let sequence = Int(parts[1]), sequence > 0
        else { return nil }
        return (session, sequence)
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }
}

/// Where a live connection's frames go out. The socket of one connect, so a frame queued for it never goes
/// out on the next.
nonisolated protocol LiveFrameSocket: AnyObject, Sendable {
    /// False once the socket closed or is closing.
    var isOpen: Bool { get }
    func send(text: String)
}

nonisolated extension URLSessionWebSocketTask: LiveFrameSocket {
    var isOpen: Bool { state == .running }

    func send(text: String) {
        send(.string(text)) { _ in }
    }
}

/// Seals and sends a connection's frames one after another, off the main actor. A whole canvas for a
/// partner who joins took 10 to 25 ms to encode and seal there. The connection takes each frame's slot in
/// order (`LiveFrameSeal.nextSlot`), and the outbox makes and sends the frames in that order, each on the
/// socket it was queued for. A frame whose socket closed meanwhile is dropped unmade, as one sent while
/// offline always was: the next connect sends the whole drawing again.
nonisolated final class LiveFrameOutbox: Sendable {
    private struct Job: Sendable {
        let socket: any LiveFrameSocket
        let make: @Sendable () throws -> String
    }

    private static let logger = Logger(subsystem: "no.paeonia.app", category: "LiveRelay")
    private let jobs: AsyncStream<Job>.Continuation

    /// `room` names the room in the one note the outbox writes when a frame could not be made.
    init(room: String) {
        let (stream, jobs) = AsyncStream.makeStream(of: Job.self)
        self.jobs = jobs
        Task.detached(priority: .userInitiated) {
            // A stream of failures, such as while the keys are locked, notes one.
            var hasNotedFailure = false
            for await job in stream where job.socket.isOpen {
                do {
                    let text = try job.make()
                    // A whole canvas takes a while, and the socket may have closed meanwhile.
                    if job.socket.isOpen { job.socket.send(text: text) }
                } catch {
                    guard !hasNotedFailure else { continue }
                    hasNotedFailure = true
                    Self.logger.notice(
                        "Live room \(room, privacy: .public): a frame was not sealed, so it was not sent")
                }
            }
        }
    }

    deinit {
        jobs.finish()
    }

    /// Queues a frame for `socket`. `make` runs off the main actor after every frame queued before it.
    func send(on socket: any LiveFrameSocket, _ make: @escaping @Sendable () throws -> String) {
        jobs.yield(Job(socket: socket, make: make))
    }
}
