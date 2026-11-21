import SwiftUI

/// The live camera in the story composer, with the round shutter button at the bottom
/// center, the switch-camera button on its right and, on the back camera, the flashlight
/// button in the top right corner. The shutter's left side is kept clear for sliding to
/// lock a video. Without camera access it says why and offers Settings. A recording
/// that could not be made ready offers Try again and Delete.
struct StoryViewfinder: View {
    let model: StoryComposerModel
    let shape: RoundedRectangle

    @Environment(\.openURL) private var openURL

    /// Behind the small controls on the camera and the photo, so they read on any picture.
    static var controlBackdrop: Color { .black.opacity(0.4) }

    var body: some View {
        ZStack {
            Color.black
            switch model.availability {
            case .ready:
                StoryCameraPreview(view: model.cameraPreview)
                    .accessibilityHidden(true)
            case .denied:
                message(.storiesComposerCameraDenied, showsSettings: true)
            case .unavailable:
                message(.storiesComposerCameraUnavailable, showsSettings: false)
            case .unknown:
                ProgressView().tint(.white)
            }
            if model.isDimmed {
                Self.controlBackdrop
            }
            if model.isPreparing {
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel(Text(.storiesComposerPreparing))
            }
            if model.failedRecording != nil {
                failedRecording
            }
        }
        .clipShape(shape)
        .overlay(alignment: .bottom) {
            if model.availability == .ready, model.failedRecording == nil {
                shutterRow
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.availability == .ready, model.failedRecording == nil, model.hasTorch {
                torchButton
            }
        }
        .onChange(of: model.failedRecording != nil) { _, failed in
            if failed {
                AccessibilityNotification.Announcement(String(localized: .storiesComposerRecordingNotReady)).post()
            }
        }
    }

    private var failedRecording: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "video.badge.exclamationmark")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text(.storiesComposerRecordingNotReady)
                .font(PaeoniaTypography.body)
                .multilineTextAlignment(.center)
            Button {
                model.retryFailedRecording()
            } label: {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            Button(role: .destructive) {
                model.deleteFailedRecording()
            } label: {
                Text(.storiesComposerDeleteRecording)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        }
        .foregroundStyle(.white)
        .padding(PaeoniaSpacing.space24)
    }

    private var shutterRow: some View {
        StoryShutterButton(
            shutter: model.shutter,
            isDisabled: model.isPreparing,
            onPressBegan: model.pressBegan,
            onPressEnded: model.pressEnded,
            onLock: model.lockRecording,
            onTakePhoto: { Task { await model.takePhoto() } },
            onRecord: { Task { await model.recordVideo() } },
            onStopRecording: model.stopRecording
        )
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            Button {
                Task { await model.flipCamera() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                    .background(Self.controlBackdrop, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(.storiesComposerFlipCamera))
            .padding(.trailing, PaeoniaSpacing.space24)
            .disabled(model.shutter != .idle || model.isPreparing)
            .opacity(model.isRecording ? 0 : 1)
        }
        .padding(.bottom, PaeoniaSpacing.space24)
    }

    /// Stays while a video records, so the light can go on or off mid-video.
    private var torchButton: some View {
        Button {
            PaeoniaHaptics.flashlightSwitched(on: !model.isTorchOn)
            Task { await model.toggleTorch() }
        } label: {
            Image(systemName: model.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .accessibilityLabel(Text(.storiesComposerFlashlight))
                .font(.title3.weight(.semibold))
                .foregroundStyle(model.isTorchOn ? .black : .white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .background(model.isTorchOn ? Color.white : Self.controlBackdrop, in: Circle())
                // The margin to the corner is part of the button, so a tap near the circle counts.
                .padding(PaeoniaSpacing.space12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.isTorchOn ? [.isToggle, .isSelected] : .isToggle)
        .disabled(model.isPreparing)
    }

    private func message(_ text: LocalizedStringResource, showsSettings: Bool) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "camera")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.body)
                .multilineTextAlignment(.center)
            if showsSettings {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text(.commonOpenSettings)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
            }
        }
        .foregroundStyle(.paeoniaTextSecondary)
        .padding(PaeoniaSpacing.space24)
    }
}
