import Foundation

/// When the drawing phone may answer a request for its whole canvas. One answer can be a few
/// MiB, and a partner could ask with a 100 byte message as often as they like. The relay closes
/// a socket that sends more than its budget and keeps the budget across a reconnect, so answers
/// spend only part of it and leave the rest for live strokes. A few answers go out at once, so a
/// partner who rejoins twice quickly gets the canvas each time. After those, an answer waits at
/// least `interval` after the last one, and long enough for its bytes to come back at
/// `bytesPerSecond`, about 21 seconds for the largest canvas.
nonisolated struct WidgetLiveSnapshotPacing {
    static let burst = 3

    /// What the relay lets one person send: `BYTE_BURST` at once and `BYTES_PER_SECOND` after
    /// that (`relay/src/room.ts`). Change these with it.
    static let relayByteBurst = 12 * 1_048_576
    static let relayBytesPerSecond = 256 * 1_024

    /// Three of the largest canvases, about 2.7 MiB each, with a quarter of the relay's burst left.
    static let byteBurst = relayByteBurst * 3 / 4
    static let bytesPerSecond = relayBytesPerSecond / 2

    /// The shortest wait between answers once the burst is spent. Zero never waits.
    let interval: TimeInterval
    /// Answers and bytes that may go out now, as of `countedAt`.
    private var answers = Double(burst)
    private var bytes = Double(byteBurst)
    private var countedAt: TimeInterval?

    init(interval: TimeInterval) {
        self.interval = interval
    }

    /// Seconds until an answer of `size` bytes may go out, zero for now.
    func wait(bytes size: Int, now: TimeInterval) -> TimeInterval {
        guard interval > 0 else { return 0 }
        let available = available(at: now)
        let forAnswer = (1 - available.answers) * interval
        let forBytes = (Double(min(size, Self.byteBurst)) - available.bytes) / Double(Self.bytesPerSecond)
        return max(0, forAnswer, forBytes)
    }

    /// An answer of `size` bytes went out at `now`.
    mutating func record(bytes size: Int, now: TimeInterval) {
        guard interval > 0 else { return }
        let available = available(at: now)
        answers = available.answers - 1
        bytes = available.bytes - Double(size)
        countedAt = now
    }

    private func available(at now: TimeInterval) -> (answers: Double, bytes: Double) {
        guard let countedAt else { return (answers, bytes) }
        let seconds = now - countedAt
        return (
            min(Double(Self.burst), answers + seconds / interval),
            min(Double(Self.byteBurst), bytes + seconds * Double(Self.bytesPerSecond))
        )
    }
}
