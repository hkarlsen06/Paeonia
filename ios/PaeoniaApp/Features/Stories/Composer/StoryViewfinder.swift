import PhotosUI
import SwiftUI

/// The story composer's camera, filling the whole screen. A tap focuses where it lands, a double
/// tap switches camera, a pinch zooms and a swipe to the right closes it. The close button sits in
/// the top left corner, and the switch-camera, flashlight and photo library buttons in a column in
/// the top right, under the partner's avatar (`StoryTopRow`). The round shutter sits at the bottom
/// center, and the phone's buttons press it too (`cameraButtons`). The zoom slider shows above it
/// while a pinch zooms, and fades a moment after. With extra controls it stays in reach without a
/// pinch. The shutter's left side is kept clear for sliding to lock a video.
/// Without camera access it says why and offers Settings.
/// A recording that could not be made ready offers Try again and Delete.
struct StoryViewfinder: View {
    let model: StoryComposerModel
    /// On the picture only, so it never takes the shutter's or the slider's drags.
    var closeSwipe: StoryComposerSwipe?
    /// Nil in the camera tab, which the person leaves with the tab bar. The bar then lies on the
    /// picture, and the shutter above it.
    var onClose: (() -> Void)?
    /// The screen is in front, so the volume buttons and Camera Control may be the shutter.
    let isInFront: Bool

    @State private var pickerItem: PhotosPickerItem?
    @State private var focusMark: FocusMark?
    /// The zoom when the pinch began, while one runs. A gesture state, so a pinch that is cancelled
    /// also lets go.
    @GestureState private var pinchStart: Double?
    @State private var isShowingZoom = false
    @State private var isDraggingZoom = false
    @State private var torchInFlight = false
    @Environment(\.openURL) private var openURL
    @Environment(\.partnerOverlayTabIsActive) private var isFrontTab
    @AccessibilityPresentation(.controls) private var showsControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Behind the small controls on the camera, so they read on any picture.
    static var controlBackdrop: Color { .black.opacity(0.4) }

    private var isLive: Bool {
        model.availability == .ready && model.failedRecording == nil && !model.hasNoPicture
    }

    /// The shutter is taking a photo or recording, or a video is being made ready.
    private var isBusy: Bool {
        model.shutter != .idle || model.isPreparing
    }

    var body: some View {
        // The controls stay inside the safe area, and the picture behind them fills the screen.
        Color.clear
            .overlay { cameraStatus }
            .overlay(alignment: .top) {
                StoryTopRow(isHeld: model.isRecording) {
                    // The editor's close button comes in the same corner.
                    if let onClose { closeButton(onClose) } else { StoryTopRowGap() }
                } trailing: {
                    rail
                }
            }
            .overlay(alignment: .bottom) {
                if isLive { shutterArea.paeoniaBannerBottomEdge(isActive: isFrontTab) }
            }
            .darkStatusBarText(model.wantsDarkStatusBar && isLive && model.showsLivePreview && !model.isDimmed)
            .background { stage.closing(with: closeSwipe).ignoresSafeArea() }
            // Not before the picture shows, or while none does.
            .cameraButtons(
                isOn: isInFront && isLive && model.showsLivePreview && !model.isPreparing,
                onPressBegan: { model.pressBegan(by: .button) },
                onPressEnded: { model.pressEnded(by: .button, cancelled: $0) }
            )
            .onChange(of: model.failedRecording != nil) { _, failed in
                if failed {
                    AccessibilityNotification.Announcement(String(localized: .storiesComposerRecordingNotReady)).post()
                }
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                pickerItem = nil
                model.loadPicked(item)
            }
            // Starts again with each change, so the slider stays while the zoom moves.
            .task(id: ZoomActivity(
                isShown: isShowingZoom, isHeld: pinchStart != nil || isDraggingZoom, factor: model.zoom?.factor
            )) {
                guard isShowingZoom, pinchStart == nil, !isDraggingZoom else { return }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isShowingZoom = false }
            }
    }

    private struct ZoomActivity: Equatable {
        let isShown: Bool
        let isHeld: Bool
        let factor: Double?
    }

    private var stage: some View {
        ZStack {
            Color.black
            if model.availability == .ready { camera }
            if model.isDimmed {
                Self.controlBackdrop
                    .allowsHitTesting(false)
            }
            if model.isPreparing {
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel(Text(.storiesComposerPreparing))
            }
        }
    }

    @ViewBuilder
    private var cameraStatus: some View {
        if !model.isPreparing, !isLive {
            ScrollView {
                if model.failedRecording != nil {
                    failedRecording
                } else {
                    switch model.availability {
                    case .ready:
                        message(.storiesComposerCameraUnavailable, button: .commonTryAgain, action: model.retryCamera)
                    case .denied:
                        message(.storiesComposerCameraDenied, button: .commonOpenSettings) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    case .unavailable: message(.storiesComposerCameraUnavailable)
                    case .unknown: PaeoniaLoadingState { ProgressView().tint(.white) }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, Self.controlSize + PaeoniaSpacing.space24)
            .closing(with: closeSwipe)
        }
    }

    // MARK: - Camera

    /// The live picture with its gestures. The focus square is drawn in the same frame as the
    /// picture, so a tap's spot is also the camera preview's own point.
    private var camera: some View {
        preview
            .accessibilityHidden(true)
            // Black until the camera's frames are live, then they fade in.
            .overlay {
                Color.black
                    .opacity(model.showsLivePreview ? 0 : 1)
                    .animation(PaeoniaMotion.buttonPress, value: model.showsLivePreview)
                    .allowsHitTesting(false)
            }
            .overlay {
                if let focusMark {
                    StoryFocusMark()
                        .position(focusMark.point)
                        .id(focusMark.id)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                TapGesture(count: 2).onEnded { Task { await model.flipCamera() } },
                isEnabled: isLive && !model.isPreparing
            )
            // Alongside the double tap instead of after it fails, so focus does not wait.
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    model.focus(at: value.location)
                    focusMark = FocusMark(point: value.location)
                },
                isEnabled: isLive && !model.isPreparing
            )
            .simultaneousGesture(pinch, isEnabled: isLive && model.zoom != nil)
    }

    @ViewBuilder
    private var preview: some View {
        #if DEBUG
        if let picture = DeveloperCameraPicture.image {
            Color.clear.overlay { Image(uiImage: picture).resizable().scaledToFill() }.clipped()
        } else {
            StoryCameraPreview(view: model.cameraPreview)
        }
        #else
        StoryCameraPreview(view: model.cameraPreview)
        #endif
    }

    /// Zooms from where the camera was when the pinch began, within its range. The slider reads
    /// the same zoom, so it follows.
    private var pinch: some Gesture {
        MagnifyGesture()
            .updating($pinchStart) { value, start, _ in
                guard let zoom = model.zoom else { return }
                let from = start ?? zoom.factor
                start = from
                model.setZoom(from * value.magnification)
            }
            .onChanged { _ in
                guard !isShowingZoom else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isShowingZoom = true }
            }
    }

    private struct FocusMark {
        let id = UUID()
        let point: CGPoint
    }

    // MARK: - Controls

    private func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: Self.controlSize))
        .accessibilityLabel(Text(.commonClose))
        .accessibilityIdentifier("story.composer.cancel")
    }

    /// Switch camera, flashlight and the photo library, top to bottom. The flashlight stays while a
    /// video records, so the light can go on or off mid-video.
    private var rail: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if isLive {
                Button {
                    Task { await model.flipCamera() }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: Self.controlSize))
                .accessibilityLabel(Text(.storiesComposerFlipCamera))
                .disabled(isBusy)
                .opacity(model.isRecording ? 0 : 1)
                if model.hasTorch {
                    torchButton
                }
            }
            // The default encoding, so Photos renders a slow-motion video's slow parts. Its
            // original file plays at normal speed.
            PhotosPicker(selection: $pickerItem, matching: .any(of: [.images, .videos])) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .buttonStyle(PaeoniaGlassCircleButtonStyle(face: Self.controlSize))
            .accessibilityLabel(Text(.storiesComposerChoosePhoto))
            .disabled(isBusy || model.failedRecording != nil)
            .opacity(model.isRecording ? 0 : 1)
        }
    }

    private var torchButton: some View {
        Button {
            guard !torchInFlight else { return }
            torchInFlight = true
            let wasOn = model.isTorchOn
            Task {
                defer { torchInFlight = false }
                await model.toggleTorch()
                guard model.hasTorch, isLive, model.isTorchOn != wasOn else { return }
                PaeoniaHaptics.flashlightSwitched(on: model.isTorchOn)
            }
        } label: {
            Image(systemName: model.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(model.isTorchOn ? .black : .white)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .frame(width: Self.controlSize, height: Self.controlSize)
                .background {
                    if model.isTorchOn { Circle().fill(.white) }
                }
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: Self.controlSize))
        .accessibilityLabel(Text(.storiesComposerFlashlight))
        .accessibilityAddTraits(model.isTorchOn ? [.isToggle, .isSelected] : .isToggle)
        .disabled(model.isPreparing)
    }

    /// The zoom slider above the shutter, while a pinch zooms. It can show while a video records.
    private var shutterArea: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if let zoom = model.zoom, isShowingZoom || showsControls {
                CameraZoomSlider(
                    zoom: zoom, identifier: "story.composer.zoom", setZoom: model.setZoom,
                    onEditingChanged: { isDraggingZoom = $0 }
                )
                .frame(maxWidth: Self.sliderWidth)
                .disabled(model.isPreparing)
                .transition(.opacity)
            }
            StoryShutterButton(
                shutter: model.shutter,
                isDisabled: model.isPreparing,
                onPressBegan: { model.pressBegan(by: .finger) },
                onPressEnded: { model.pressEnded(by: .finger, cancelled: $0) },
                onLock: model.lockRecording,
                onTakePhoto: model.takePhoto,
                onRecord: { Task { await model.recordVideo() } },
                onStopRecording: model.stopRecording
            )
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.bottom, PaeoniaSpacing.space24)
    }

    private static let controlSize = PaeoniaSpacing.compactButtonHeight
    private static let sliderWidth: CGFloat = 260
}

private extension View {
    @ViewBuilder
    func closing(with swipe: StoryComposerSwipe?) -> some View {
        if let swipe { gesture(swipe) } else { self }
    }
}

// MARK: - States without a picture

extension StoryViewfinder {
    private var failedRecording: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "video.badge.exclamationmark")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text(.storiesComposerRecordingNotReady)
                .font(PaeoniaTypography.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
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
        .paeoniaReadableWidth()
    }

    private func message(
        _ text: LocalizedStringResource, button: LocalizedStringResource? = nil, action: @escaping () -> Void = {}
    ) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "camera")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(action: action) { Text(button) }
                    .buttonStyle(PaeoniaQuietButtonStyle())
            }
        }
        .foregroundStyle(.paeoniaTextSecondary)
        .padding(PaeoniaSpacing.space24)
        .paeoniaReadableWidth()
    }
}

/// The square that shows where a tap focused. It settles from a little larger, then fades.
private struct StoryFocusMark: View {
    @State private var isSettled = false
    @State private var isFaded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size: CGFloat = 72

    var body: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius8, style: .continuous)
            .strokeBorder(.white, lineWidth: 1.5)
            .frame(width: Self.size, height: Self.size)
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 2)
            .scaleEffect(isSettled || reduceMotion ? 1 : 1.3)
            .opacity(isFaded ? 0 : 1)
            .task {
                withAnimation(PaeoniaMotion.dragRelease) { isSettled = true }
                try? await Task.sleep(for: .seconds(0.8))
                guard !Task.isCancelled else { return }
                withAnimation(PaeoniaMotion.stateChange) { isFaded = true }
            }
            .accessibilityHidden(true)
    }
}
