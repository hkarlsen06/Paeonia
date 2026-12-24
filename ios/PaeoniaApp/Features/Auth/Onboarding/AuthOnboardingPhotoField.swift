import AVFoundation
import PhotosUI
import SwiftUI

/// How profile setup points at a missing photo. Continue tried without one keeps
/// the callout up until a photo is in. The Continue button also shakes the photo
/// each time; the keyboard's Continue key only brings up the callout.
struct AuthOnboardingPhotoNudge: Equatable {
    private(set) var showsCallout = false
    private(set) var shakes = 0

    mutating func point() {
        showsCallout = true
    }

    mutating func shake() {
        showsCallout = true
        shakes += 1
    }
}

/// The photo picker on profile setup. Without a photo it is a dashed circle that asks
/// for one. After Continue without a photo, its ring warms to the accent color and a
/// callout under it says why. The Continue button also shakes the circle and makes it
/// glow twice. The callout opens the picker too. Reduce Motion keeps the color change
/// and fades the callout in, without the shake or the glow.
struct AuthOnboardingPhotoField: View {
    @Binding var selection: PhotosPickerItem?
    let onCapture: (Data) -> Void
    let image: Image?
    let savedPhotoAssetID: UUID?
    let name: String
    let nudge: AuthOnboardingPhotoNudge
    let isLoading: Bool
    let isDisabled: Bool
    let isFocused: AccessibilityFocusState<Bool>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shakes = 0
    @State private var showsSourceMenu = false
    @State private var showsLibrary = false
    @State private var showsCamera = false
    @State private var showsCameraDenied = false
    @State private var capturedPhoto: Data?
    @Environment(\.openURL) private var openURL

    private var hasPhoto: Bool {
        image != nil || savedPhotoAssetID != nil
    }

    private var showsCallout: Bool {
        nudge.showsCallout && !hasPhoto
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            picker

            if showsCallout {
                callout
                    .transition(calloutTransition)
            } else if !hasPhoto {
                Text(.authOnboardingProfilePhotoExplanation)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .confirmationDialog(Text(.authOnboardingProfilePhotoAdd), isPresented: $showsSourceMenu) {
            Button { showsLibrary = true } label: { Text(.authOnboardingProfilePhotoChooseFromLibrary) }
                .accessibilityIdentifier("auth.onboarding.photoLibrary")
            Button {
                Task {
                    if await AVCaptureDevice.requestAccess(for: .video) {
                        showsCamera = true
                    } else {
                        showsCameraDenied = true
                    }
                }
            } label: { Text(.authOnboardingProfilePhotoTakePhoto) }
        }
        .photosPicker(isPresented: $showsLibrary, selection: $selection, matching: .images)
        .fullScreenCover(isPresented: $showsCamera, onDismiss: cameraClosed) {
            DailyCameraPicker { capturedPhoto = $0 }.ignoresSafeArea()
        }
        .alert(Text(.storiesComposerCameraDenied), isPresented: $showsCameraDenied) {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: { Text(.commonOpenSettings) }
            Button { showsLibrary = true } label: { Text(.authOnboardingProfilePhotoChooseFromLibrary) }
                .accessibilityIdentifier("auth.onboarding.photoLibrary")
            Button(role: .cancel) {} label: { Text(.commonCancel) }
        }
    }

    private func choosePhoto() {
        if DailyCameraPicker.isAvailable {
            showsSourceMenu = true
        } else {
            showsLibrary = true
        }
    }

    /// The crop sheet can present once the camera has dismissed.
    private func cameraClosed() {
        guard let capturedPhoto else { return }
        self.capturedPhoto = nil
        onCapture(capturedPhoto)
    }

    private var picker: some View {
        Button(action: choosePhoto) {
            AuthOnboardingPhotoPreview(
                image: image,
                savedPhotoAssetID: savedPhotoAssetID,
                name: name,
                isWarm: showsCallout
            )
            .overlay {
                if isLoading {
                    Circle()
                        .fill(Color.paeoniaBackgroundPrimary.paeoniaShade(.strong))
                        .overlay { ProgressView().tint(.white) }
                }
            }
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(isDisabled || isLoading)
        .onChange(of: nudge.shakes) { _, _ in
            if !reduceMotion { shakes += 1 }
        }
        .keyframeAnimator(
            initialValue: NudgeFrame(),
            trigger: shakes
        ) { [reduceMotion] content, frame in
            content
                .background {
                    Circle()
                        .fill(Color.paeoniaAccentPrimary.paeoniaShade(.strong))
                        .blur(radius: 16)
                        .opacity(reduceMotion ? 0 : frame.glow)
                        .scaleEffect(reduceMotion ? 1 : 1 + frame.glow * 0.15)
                }
                .offset(x: reduceMotion ? 0 : frame.shake)
        } keyframes: { _ in
            KeyframeTrack(\.shake) {
                // A damped "no": swings that start at 15 points and settle in about
                // half a second.
                CubicKeyframe(-15, duration: 0.07)
                CubicKeyframe(13, duration: 0.09)
                CubicKeyframe(-9, duration: 0.09)
                CubicKeyframe(5, duration: 0.08)
                CubicKeyframe(-2, duration: 0.07)
                CubicKeyframe(0, duration: 0.08)
            }
            KeyframeTrack(\.glow) {
                CubicKeyframe(1, duration: 0.25)
                CubicKeyframe(0.2, duration: 0.3)
                CubicKeyframe(0.9, duration: 0.3)
                CubicKeyframe(0, duration: 0.45)
            }
        }
        .accessibilityLabel(Text(hasPhoto ? .authOnboardingProfilePhotoChange : .authOnboardingProfilePhotoAdd))
        .accessibilityValue(isLoading ? Text(.settingsProfilePhotoLoading) : Text(verbatim: ""))
        .accessibilityHint(showsCallout ? Text(.authOnboardingProfilePhotoRequired) : Text(verbatim: ""))
        .accessibilityFocused(isFocused)
        .accessibilityIdentifier("auth.onboarding.profilePhoto")
    }

    private var callout: some View {
        Button(action: choosePhoto) {
            AuthOnboardingPhotoCallout()
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(isDisabled || isLoading)
        .accessibilityIdentifier("auth.onboarding.profilePhotoCallout")
    }

    /// An inserted view gets its final place at once while the content under it is
    /// still moving down, so the callout waits a beat and grows into the gap instead
    /// of drawing over the title.
    private var calloutTransition: AnyTransition {
        reduceMotion
            ? .asymmetric(
                insertion: .opacity.animation(PaeoniaMotion.stateChange.delay(Self.calloutDelay)),
                removal: .opacity
            )
            : .asymmetric(
                insertion: .scale(scale: 0.8, anchor: .top).combined(with: .opacity)
                    .animation(PaeoniaMotion.cardReveal.delay(Self.calloutDelay)),
                removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top))
            )
    }

    private static let calloutDelay: TimeInterval = 0.15
}

/// One frame of the nudge: how far the photo is pushed sideways and how bright its
/// glow is, from 0 to 1.
private struct NudgeFrame {
    var shake: CGFloat = 0
    var glow: CGFloat = 0
}

/// The bubble under the photo that says a photo is needed, with a small arrow up at it.
private struct AuthOnboardingPhotoCallout: View {
    private static let arrowSize = CGSize(width: 20, height: 9)

    var body: some View {
        let shape = CalloutBubbleShape(arrowSize: Self.arrowSize)

        HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "camera.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)

            Text(.authOnboardingProfilePhotoRequired)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space12)
        .padding(.top, Self.arrowSize.height)
        .background {
            shape
                .fill(.paeoniaSurfacePrimary)
                .overlay {
                    shape.fill(Color.paeoniaAccentWell)
                }
                .overlay {
                    shape.stroke(
                        Color.paeoniaAccentPrimary.paeoniaShade(.medium),
                        lineWidth: PaeoniaRadius.strokeDefault
                    )
                }
        }
        .contentShape(shape)
    }
}

/// A rounded rectangle with a small triangle on top, in the middle, pointing up.
nonisolated private struct CalloutBubbleShape: Shape {
    let arrowSize: CGSize

    func path(in rect: CGRect) -> Path {
        let body = CGRect(
            x: rect.minX,
            y: rect.minY + arrowSize.height,
            width: rect.width,
            height: rect.height - arrowSize.height
        )
        let bubble = Path(roundedRect: body, cornerRadius: PaeoniaRadius.radius16, style: .continuous)

        var arrow = Path()
        arrow.move(to: CGPoint(x: rect.midX - arrowSize.width / 2, y: body.minY + 1))
        arrow.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.minY),
            control: CGPoint(x: rect.midX - arrowSize.width / 6, y: body.minY)
        )
        arrow.addQuadCurve(
            to: CGPoint(x: rect.midX + arrowSize.width / 2, y: body.minY + 1),
            control: CGPoint(x: rect.midX + arrowSize.width / 6, y: body.minY)
        )
        arrow.closeSubpath()

        return bubble.union(arrow)
    }
}
