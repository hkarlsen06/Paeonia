import CropViewController
import Foundation
import SwiftUI
import TOCropViewController
import UIKit

/// Shared square crop sheet for profile images. Display surfaces can still
/// choose their own clipping shape after the cropped image is saved.
///
/// Callers present it with `.sheet(item:)`. Swipe-down is disabled so a crop only
/// ends through the Cancel and Done buttons, which keeps `onCancel` reliable.
struct PaeoniaProfileImageCropSheet: View {
    let image: UIImage
    let onCrop: (UIImage) -> Void
    let onCancel: () -> Void

    @State private var framingController = ProfilePhotoFramingController()
    @State private var framingDraft: FramingDraft?
    @AccessibilityPresentation(.controls) private var showsControls

    private struct FramingDraft: Identifiable {
        let id = UUID()
        let framing: ProfilePhotoFraming
    }

    var body: some View {
        VStack(spacing: 0) {
            CropControllerRepresentable(
                image: image, onCrop: onCrop, onCancel: onCancel,
                framingController: framingController
            )
            if showsControls {
                Button(.imageCropAdjustFraming) {
                    guard let crop = framingController.cropController?.imageCropFrame else { return }
                    framingDraft = FramingDraft(framing: ProfilePhotoFraming(imageSize: image.size, crop: crop))
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .padding(PaeoniaSpacing.space12)
                .accessibilityIdentifier("imageCrop.adjustFraming")
            }
        }
        .background(Color.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        // Present the draft itself. A separate Boolean can present before the optional content updates.
        .sheet(item: $framingDraft) { draft in
            ProfilePhotoFramingSheet(image: image, onApply: { crop in
                framingController.cropController?.imageCropFrame = crop
            }, framing: draft.framing)
        }
    }
}

/// The existing third-party cropper is UIKit-only. Keep its public crop rectangle
/// API behind the same adapter; the additional framing controls are native SwiftUI.
private final class ProfilePhotoFramingController {
    weak var cropController: CropViewController?
}

private struct CropControllerRepresentable: UIViewControllerRepresentable {
    let image: UIImage
    let onCrop: (UIImage) -> Void
    let onCancel: () -> Void

    let framingController: ProfilePhotoFramingController

    func makeUIViewController(context: Context) -> UINavigationController {
        let cropViewController = CropViewController(croppingStyle: .default, image: image)
        cropViewController.delegate = context.coordinator
        framingController.cropController = cropViewController
        cropViewController.overrideUserInterfaceStyle = .dark
        cropViewController.rotateButtonsHidden = true
        cropViewController.rotateClockwiseButtonHidden = true
        cropViewController.aspectRatioPreset = CGSize(width: 1, height: 1)
        cropViewController.aspectRatioLockEnabled = true
        cropViewController.resetAspectRatioEnabled = false
        cropViewController.aspectRatioPickerButtonHidden = true
        cropViewController.doneButtonTitle = String(localized: .imageCropDone)
        cropViewController.cancelButtonTitle = String(localized: .commonCancel)
        // From iOS 26 the toolbar shows only icon buttons, which ignore the titles
        // above and have no labels of their own, so VoiceOver read the checkmark as "selected".
        let toolbar = cropViewController.toolbar
        toolbar.doneIconButton.accessibilityLabel = String(localized: .imageCropDone)
        toolbar.doneIconButton.accessibilityIdentifier = "imageCrop.done"
        toolbar.cancelIconButton.accessibilityLabel = String(localized: .commonCancel)
        toolbar.cancelIconButton.accessibilityIdentifier = "imageCrop.cancel"
        toolbar.resetButton.accessibilityLabel = String(localized: .imageCropResetFraming)
        toolbar.resetButton.accessibilityIdentifier = "imageCrop.reset"

        let navigationController = UINavigationController(rootViewController: cropViewController)
        navigationController.modalPresentationStyle = .fullScreen
        navigationController.overrideUserInterfaceStyle = .dark
        return navigationController
    }

    func updateUIViewController(_: UINavigationController, context _: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onCrop: onCrop, onCancel: onCancel)
    }

    final class Coordinator: NSObject, CropViewControllerDelegate {
        private let onCrop: (UIImage) -> Void
        private let onCancel: () -> Void

        init(onCrop: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
            self.onCrop = onCrop
            self.onCancel = onCancel
        }

        func cropViewController(
            _: CropViewController,
            didCropToImage image: UIImage,
            withRect _: CGRect,
            angle _: Int
        ) {
            onCrop(image)
        }

        func cropViewController(
            _: CropViewController,
            didCropToCircularImage image: UIImage,
            withRect _: CGRect,
            angle _: Int
        ) {
            onCrop(image)
        }

        func cropViewController(
            _: CropViewController,
            didFinishCancelled cancelled: Bool
        ) {
            if cancelled {
                onCancel()
            }
        }
    }
}
