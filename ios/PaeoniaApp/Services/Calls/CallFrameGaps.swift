import Foundation

/// When a video's frames have stopped long enough that its last frame would stand still. A gap
/// counts from 1 second, or from 3 times the usual gap between frames when the video is slow, up
/// to 3 seconds, so video that runs at 1 or 2 frames a second on a weak connection is not
/// called stalled between each frame. The freeze count in WebRTC's stats also starts from 3 times
/// the average gap over the last 30 frames, with a floor of the average plus 150 ms, which suits a
/// counter more than a blur on screen.
nonisolated struct CallFrameGaps {
    static let minStall: TimeInterval = 1
    static let maxStall: TimeInterval = 3
    static let averagedFrames = 30

    private var lastFrame: TimeInterval?
    private var intervals: [TimeInterval] = []

    mutating func frameArrived(at time: TimeInterval) {
        if let lastFrame {
            intervals.append(time - lastFrame)
            if intervals.count > Self.averagedFrames {
                intervals.removeFirst()
            }
        }
        lastFrame = time
    }

    /// Nothing is stalled before the first frame.
    func isStalled(at time: TimeInterval) -> Bool {
        guard let lastFrame else { return false }
        return time - lastFrame >= threshold
    }

    private var threshold: TimeInterval {
        guard !intervals.isEmpty else { return Self.minStall }
        let average = intervals.reduce(0, +) / Double(intervals.count)
        return min(max(3 * average, Self.minStall), Self.maxStall)
    }
}
