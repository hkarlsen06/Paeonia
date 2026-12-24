import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Alice's phone sends frames through the outbox, and Bob's takes them. All keys and content are synthetic.
@MainActor
struct LiveFrameOutboxTests {
    /// What the outbox did, from any thread, and a wait until it did `count` things.
    private nonisolated final class Recorder: Sendable {
        private let values = Mutex<[String]>([])
        private let changes: AsyncStream<Void>.Continuation
        private let changed: AsyncStream<Void>

        init() {
            (changed, changes) = AsyncStream.makeStream()
        }

        var all: [String] { values.withLock { $0 } }

        func append(_ value: String) {
            values.withLock { $0.append(value) }
            changes.yield()
        }

        func waitFor(_ count: Int) async {
            guard all.count < count else { return }
            for await _ in changed where all.count >= count { return }
        }
    }

    /// A socket that keeps what it was sent.
    private nonisolated final class RecordingSocket: LiveFrameSocket {
        private let open = Mutex(true)
        let sent = Recorder()

        var isOpen: Bool { open.withLock { $0 } }

        func close() {
            open.withLock { $0 = false }
        }

        func send(text: String) {
            sent.append(text)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func framesGoOutInTheOrderOfTheirSlotsOffTheMainActor() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var sender = LiveFrameSeal(room: .canvas, encryption: alice)
        var receiver = LiveFrameSeal(room: .canvas, encryption: bob)
        let outbox = LiveFrameOutbox(room: "canvas")
        let socket = RecordingSocket()
        let threads = Recorder()
        // A whole canvas first, so the small frames after it would overtake it if anything ran out of order.
        let canvas = #"{"type":"ops","upserts":""# + String(repeating: "A", count: 2_700_000) + #""}"#
        let frames = [canvas] + (1...40).map { #"{"type":"live","id":"s","points":[[\#($0),0,0,0,0]]}"# }
        for frame in frames {
            let slot = sender.nextSlot()
            outbox.send(on: socket) {
                threads.append(Thread.isMainThread ? "main" : "other")
                return try LiveFrameSeal.seal(frame, in: slot, encryption: alice)
            }
        }
        await socket.sent.waitFor(frames.count)

        #expect(threads.all == Array(repeating: "other", count: frames.count))
        let opened = try socket.sent.all.map {
            try receiver.admit(LiveFrameSeal.open($0, room: .canvas, encryption: bob))
        }
        #expect(opened == frames)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFrameForASocketThatClosedIsNeverSentNorSentOnTheNext() async throws {
        let (alice, _) = try EncryptionFixture.makePair()
        var sender = LiveFrameSeal(room: .canvas, encryption: alice)
        let outbox = LiveFrameOutbox(room: "canvas")
        let first = RecordingSocket()
        let next = RecordingSocket()
        let started = Recorder()
        let made = Recorder()
        let release = DispatchSemaphore(value: 0)

        func send(_ frame: String, on socket: RecordingSocket, waitingFor gate: DispatchSemaphore? = nil) {
            let slot = sender.nextSlot()
            outbox.send(on: socket) {
                started.append(frame)
                _ = gate?.wait(timeout: .now() + 10)
                made.append(frame)
                return try LiveFrameSeal.seal(frame, in: slot, encryption: alice)
            }
        }
        // The first socket closes while its frames wait behind one being made, as on a reconnect.
        send(#"{"type":"hello"}"#, on: first, waitingFor: release)
        send(#"{"type":"live","id":"late"}"#, on: first)
        await started.waitFor(1)
        first.close()
        send(#"{"type":"hello","role":"next"}"#, on: next)
        release.signal()
        await next.sent.waitFor(1)

        #expect(made.all == [#"{"type":"hello"}"#, #"{"type":"hello","role":"next"}"#])
        #expect(first.sent.all.isEmpty)
        #expect(next.sent.all.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFrameMadeAfterTheKeysLockedIsNotSentAndLaterFramesStillGo() async throws {
        let pair = EncryptionFixture.Pair()
        let alice = PaeoniaEncryption(
            retries: ContentRetryStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString)))
        alice.install(pair.session(for: pair.alice))
        var sender = LiveFrameSeal(room: .canvas, encryption: alice)
        let outbox = LiveFrameOutbox(room: "canvas")
        let socket = RecordingSocket()
        let release = DispatchSemaphore(value: 0)
        let refused = Recorder()

        // The slot is taken before the keys lock, and the frame is made after.
        let held = sender.nextSlot()
        outbox.send(on: socket) {
            _ = release.wait(timeout: .now() + 10)
            do {
                return try LiveFrameSeal.seal(#"{"type":"hello"}"#, in: held, encryption: alice)
            } catch {
                refused.append("\(error)")
                throw error
            }
        }
        alice.lock()
        release.signal()
        await refused.waitFor(1)
        alice.install(pair.session(for: pair.alice))
        let after = sender.nextSlot()
        outbox.send(on: socket) {
            try LiveFrameSeal.seal(#"{"type":"hello","role":"after"}"#, in: after, encryption: alice)
        }
        await socket.sent.waitFor(1)

        #expect(refused.all.count == 1)
        #expect(socket.sent.all.count == 1)
        #expect(socket.sent.all.first?.contains(":2.") == true)
    }
}
