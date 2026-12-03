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

    /// One row like the camera-off offer's: the reason, a button that acts on it, and a ✕ that closes it.
    private func row(
        text: LocalizedStringResource, symbol: String, action: LocalizedStringResource, perform: @escaping () -> Void
    ) -> some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: symbol)
                .foregroundStyle(.paeoniaWarning)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            Button(action: perform) {
                Text(action)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextInverse)
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(.paeoniaTextPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("calls.cameraNotice.action")
            Button(action: engine.dismissCameraNotice) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(width: 36)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(.callsCameraNoticeClose))
            .accessibilityIdentifier("calls.cameraNotice.close")
        }
        .padding(.leading, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .fixedSize()
        .paeoniaGlassEffect(.regular.interactive(), in: Capsule())
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }
}
