import AppIntents
import Foundation
import Observation

/// Opens Paeonia at its camera, from the control on the Lock Screen, in Control Center or on the
/// Action button. It only leaves a request, which the app takes as the link `paeonia://camera`, so the
/// app's lock, sign-in and paywall come first as they do for any link.
///
/// The widget extension compiles it too, for the same reason as `StartPartnerCallIntent`.
struct OpenCameraIntent: AppIntent {
    static let title = LocalizedStringResource(
        "camera.openIntent.title",
        table: "Localizable",
        comment: "Name of the action that opens Paeonia's camera, from a control."
    )
    static let supportedModes: IntentModes = .foreground(.immediate)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    /// Only the control runs it.
    static var isDiscoverable: Bool { false }

    @MainActor
    func perform() -> some IntentResult {
        CameraOpenRequests.shared.leave()
        return .result()
    }
}

/// Holds the request until the app has a window to open the camera in.
@MainActor
@Observable
final class CameraOpenRequests {
    static let shared = CameraOpenRequests()
    private(set) var isWaiting = false

    func leave() { isWaiting = true }
    func take() { isWaiting = false }
}
