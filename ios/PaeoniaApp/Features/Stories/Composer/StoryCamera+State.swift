import Foundation

/// What the story camera tells its viewfinder.
nonisolated extension StoryCamera {
    /// What the viewfinder can show.
    enum Availability: Equatable, Sendable {
        case unknown
        case ready
        /// The person turned camera access off in Settings.
        case denied
        /// No camera, such as in the simulator.
        case unavailable
    }

    /// What the camera in use lets the person change.
    struct Controls: Equatable, Sendable {
        /// Only the back camera has a flashlight.
        var hasTorch = false
        /// Starts at the main lens. Nil when the camera can't zoom.
        var zoom: CameraZoom?
    }
}
