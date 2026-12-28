#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

/// A control for the Lock Screen, Control Center and the Action button that opens Paeonia's camera.
/// It says Paeonia, because the Lock Screen has the phone's own camera button too.
struct CameraControl: ControlWidget {
    static let kind = "PaeoniaCameraControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenCameraIntent()) {
                Label(.widgetCameraControlName, systemImage: "camera.fill")
            }
        }
        .displayName(.widgetCameraControlName)
        .description(.widgetCameraControlDescription)
    }
}
#endif
