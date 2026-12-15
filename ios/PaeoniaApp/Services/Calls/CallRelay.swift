import Foundation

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
    private var partnerSockets = 0 {
        didSet {
            if oldValue > 0, partnerSockets == 0 {
                onPartnerAbsent?()
            }
        }
    }

    /// Seals what this phone sends and opens only what the partner's approved device sent (`CallSignalSeal`).
    private var seal: CallSignalSeal
    /// What the connection heard, in order. One at a time, a call message is verified off the main actor, and
    /// then each is handled here, so the room's news and the partner's messages keep the order they came in.
    private let inbox: AsyncStream<Arrival>.Continuation
    /// Counts `stop()`s, so nothing heard before one reaches the call.
    private var run = 0
    /// Counts `stop()`s and `reconnectNow()`s, so the room's news about a socket this phone dropped changes
    /// nothing.
    private var socketRun = 0
    /// Whether a refused message was noted, so a stream of them notes one.
    private var hasNotedRefusal = false

    init(
        callID: UUID,
        devicesVersion: Int,
        role: CallSealedSignal.Role,
        ticketProvider: @escaping WidgetLiveConnection.TicketProvider,
        initialTicket: WidgetLiveTicket? = nil,
        encryption: PaeoniaEncryption = .shared
    ) {
        self.callID = callID
        self.devicesVersion = devicesVersion
        seal = CallSignalSeal(callID: callID, role: role, encryption: encryption)
        let (arrivals, inbox) = AsyncStream.makeStream(of: Arrival.self)
        self.inbox = inbox
        // The ticket names the call's room, so the connection's id is the call's.
        connection = WidgetLiveConnection(
            coupleID: callID,
            ticketProvider: ticketProvider,
            initialTicket: initialTicket,
            maxBackoff: Self.maxBackoff,
            keepAlive: .call,
            room: .call,
            encryption: encryption
        )
        connection.onMessage = { [weak self] message in
            self?.hear(.room(message))
        }
        connection.onCallData = { [weak self] data in
            self?.hear(.call(data))
        }
        connection.onDisconnect = { [weak self] in
            self?.hear(.disconnect)
        }
        let verifier = seal.verifier
        Task { [weak self] in
            for await arrival in arrivals {
                let ready: Ready = switch arrival.heard {
                case let .room(message): .room(message)
                case let .call(data): await .call(Self.verify(data, with: verifier))
                case .disconnect: .disconnect
                }
                self?.handle(ready, of: arrival)
            }
        }
    }

    deinit {
        inbox.finish()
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
        run += 1
        socketRun += 1
        partnerSockets = 0
    }

    /// Drops the socket and connects again at once, such as after the phone changed networks.
    func reconnectNow() {
        socketRun += 1
        partnerSockets = 0
        connection.reconnectNow()
    }

    func send(_ message: CallSignal.Message) {
        // A phone without its verified keys sends nothing, and the call does not connect.
        guard let prepared = try? seal.prepare(
            CallSignal(callID: callID, devicesVersion: devicesVersion, message: message))
        else {
            noteRefusal("this phone could not seal a call message")
            return
        }
        // Sealed off the main actor, in order. The connection notes one that fails, as when the keys lock meanwhile.
        connection.send(callSealing: { try prepared.seal() })
    }

    private nonisolated enum Heard: Sendable {
        case room(WidgetLiveMessage)
        case call(Data)
        case disconnect
    }

    private nonisolated struct Arrival: Sendable {
        let heard: Heard
        let run: Int
        let socketRun: Int
    }

    private nonisolated enum Ready: Sendable {
        case room(WidgetLiveMessage)
        case call(Result<CallSignalSeal.Opened, any Error>)
        case disconnect
    }

    private func hear(_ heard: Heard) {
        inbox.yield(Arrival(heard: heard, run: run, socketRun: socketRun))
    }

    /// A call message heard before a `reconnectNow()` still counts, as it did when it was handled at once.
    private func handle(_ ready: Ready, of arrival: Arrival) {
        guard arrival.run == run else { return }
        switch ready {
        case let .call(opened):
            receiveCall(opened)
        case let .room(message) where arrival.socketRun == socketRun:
            receivePresence(message)
        case .disconnect where arrival.socketRun == socketRun:
            partnerSockets = 0
        case .room, .disconnect:
            break
        }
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

    /// Opens the partner's message, off the main actor.
    @concurrent
    private nonisolated static func verify(
        _ data: Data, with verifier: CallSignalSeal.Verifier
    ) async -> Result<CallSignalSeal.Opened, any Error> {
        Result { try verifier.verify(data) }
    }

    private func receiveCall(_ opened: Result<CallSignalSeal.Opened, any Error>) {
        let signal: CallSignal
        do {
            signal = try seal.admit(opened.get())
        } catch CallSignalSeal.Refusal.notThisCall, CallSignalSeal.Refusal.movedAway {
            // Another call's, or late from the device the partner's call moved away from.
            return
        } catch let refusal as CallSignalSeal.Refusal {
            noteRefusal("refused a call message: \(refusal)")
            return
        } catch {
            noteRefusal("refused a call message that did not open")
            return
        }
        onSignal?(signal.message, signal.devicesVersion)
    }

    /// Says why, never what the message held.
    private func noteRefusal(_ line: String) {
        guard !hasNotedRefusal else { return }
        hasNotedRefusal = true
        CallStatsLog.note(line)
    }
}
