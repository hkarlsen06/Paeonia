#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

/// A control for the Lock Screen, Control Center and the Action button that opens Paeonia's camera.
/// It says Paeonia, and its camera has a heart for a lens, because the Lock Screen has the phone's
/// own camera button too.
struct CameraControl: ControlWidget {
    static let kind = "PaeoniaCameraControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenCameraIntent()) {
                Label(.widgetCameraControlName, image: .paeoniaCamera)
            }
        }
        .displayName(.widgetCameraControlName)
        .description(.widgetCameraControlDescription)
    }
}
#endif
