import SwiftUI
import UIKit

/// What the call says about this person's camera (`CallCameraNotice`): a line with what to do, Open Settings or
/// Try again, and a ✕, or for a notice that passes, a plain line.
struct CallCameraNoticeView: View {
    let notice: CallCameraNotice
    let engine: any CallEngineActions

    @Environment(\.openURL) private var openURL

    var body: some View {
        switch notice {
        case .denied:
            row(text: .callsCameraNoticeDenied, symbol: "video.slash.fill", action: .commonOpenSettings) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .accessibilityIdentifier("calls.cameraNotice.denied")
        case .couldNotStart:
            row(text: .callsCameraNoticeCouldNotStart, symbol: "video.slash.fill", action: .callsCameraNoticeTryAgain) {
                engine.setCameraOn(true)
            }
            .accessibilityIdentifier("calls.cameraNotice.couldNotStart")
        case let .oneCamera(isLowPowerMode):
            CallNoticeLine(
                text: isLowPowerMode ? .callsCameraNoticeOneCameraLowPower : .callsCameraNoticeOneCameraWarm,
                symbol: isLowPowerMode ? "battery.25percent" : "thermometer.medium",
                identifier: "calls.cameraNotice.oneCamera")
        case .flashlightUnavailable:
            CallNoticeLine(
                text: .callsCameraNoticeFlashlightUnavailable, symbol: "flashlight.slash",
                identifier: "calls.cameraNotice.flashlight")
        }
    }

    /// One row like the camera-off offer's (`CallNoticeRow`): the reason, a button that acts on it, and a ✕ that
    /// closes it.
    private func row(
        text: LocalizedStringResource, symbol: String, action: LocalizedStringResource, perform: @escaping () -> Void
    ) -> some View {
        CallNoticeRow {
            CallNoticeMessage(text: text, symbol: symbol, tint: .paeoniaWarning)
        } actions: {
            CallNoticeButton(title: action, action: perform)
                .accessibilityIdentifier("calls.cameraNotice.action")
            CallNoticeDismiss(label: .callsCameraNoticeClose, action: engine.dismissCameraNotice)
                .accessibilityIdentifier("calls.cameraNotice.close")
        }
    }
}
