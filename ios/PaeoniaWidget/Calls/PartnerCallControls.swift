#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

// Two controls for Control Center, the Lock Screen and the Action button. Each opens Paeonia, and
// the app starts the call (`StartPartnerCallIntent`).

struct PartnerCallControl: ControlWidget {
    static let kind = "PaeoniaPartnerCallControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: PartnerCallControlLabel(video: false)) { title in
            ControlWidgetButton(action: StartPartnerCallIntent(video: false)) {
                Label(title, systemImage: "phone.fill")
            }
        }
        .displayName(.widgetCallControlCallName)
        .description(.widgetCallControlCallDescription)
    }
}

struct PartnerVideoCallControl: ControlWidget {
    static let kind = "PaeoniaPartnerVideoCallControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: PartnerCallControlLabel(video: true)) { title in
            ControlWidgetButton(action: StartPartnerCallIntent(video: true)) {
                Label(title, systemImage: "video.fill")
            }
        }
        .displayName(.widgetCallControlVideoName)
        .description(.widgetCallControlVideoDescription)
    }
}

/// The control's label: "Call them" while the snapshot the Lock Screen widgets read says there is a
/// partner. Without one, such as after sign-out, it says to open Paeonia, which is what a tap does.
struct PartnerCallControlLabel: ControlValueProvider {
    let video: Bool

    var previewValue: String {
        String(localized: video ? .widgetCallControlVideoName : .widgetCallControlCallName)
    }

    func currentValue() async throws -> String {
        await LockScreenStateService.refreshWithinDeadline()
        // The cache exists only while the person has an active couple.
        guard LockScreenStateService.loadCache() != nil else {
            return String(localized: video ? .widgetCallControlVideoNeedsApp : .widgetCallControlCallNeedsApp)
        }
        return String(localized: video ? .widgetCallControlVideoPaired : .widgetCallControlCallPaired)
    }
}
#endif
