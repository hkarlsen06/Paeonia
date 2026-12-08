import Foundation

nonisolated enum CallCameraLens: Hashable, Sendable {
    case front
    case back

    var other: Self {
        self == .front ? .back : .front
    }
}
