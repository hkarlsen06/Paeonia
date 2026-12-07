import Foundation

nonisolated enum PaeoniaHapticCue: Equatable, Sendable {
    case tap(at: TimeInterval, intensity: Float, sharpness: Float)
    case rise(over: ClosedRange<TimeInterval>, peak: Float, sharpness: Float)
}
