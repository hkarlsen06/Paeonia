import AppIntents
import Foundation

/// Calls the partner from Paeonia's controls and widget buttons. It only leaves a start request, so
/// the call goes through `CallStarter` like the phone buttons in the app, night question included.
///
/// The widget extension compiles it too, because Apple opens the app from a control only when the
/// intent belongs to both targets. The system brings the app to the front before `perform()` runs
/// (`.foreground(.immediate)`) and runs it in the app's own process (`.main`), where the request
/// waits in memory for `CallOverlayHost`.
struct StartPartnerCallIntent: AppIntent {
    static let title = LocalizedStringResource(
        "calls.startIntent.title",
        table: "Localizable",
        comment: "Name of the action that opens Paeonia and calls the partner, from a control or a widget button."
    )
    static let supportedModes: IntentModes = .foreground(.immediate)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    /// Only the controls and widget buttons run it. Siri and Shortcuts get their own intent.
    static var isDiscoverable: Bool { false }

    @Parameter(
        title: LocalizedStringResource(
            "calls.startIntent.video",
            table: "Localizable",
            comment: "Setting of the call action. On, the call starts with the person's camera on."
        ),
        default: false
    )
    var video: Bool

    init() {}

    init(video: Bool) {
        self.video = video
    }

    @MainActor
    func perform() -> some IntentResult {
        CallStartRequests.shared.leave(CallStartRequest(video: video, source: .paeonia))
        return .result()
    }
}
