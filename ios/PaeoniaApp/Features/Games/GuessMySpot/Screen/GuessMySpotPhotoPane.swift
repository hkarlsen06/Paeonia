import SwiftUI

/// A round's photo filling its pane. A tap or a pinch opens it full screen to look closer.
/// While it downloads, the partner's blurred preview when there is one, and the
/// photo sharpens out of it. Otherwise a spinner. When it can't be fetched, a line
/// and Try again.
struct GuessMySpotPhotoPane: View {
    /// The photo's part of the room it shares with the map on the split screens. It
    /// is small because a tap opens the photo, and the map needs room to pan and zoom.
    static let splitShare: CGFloat = 0.3

    let image: UIImage?
    var preview: UIImage?
    var failed = false
    var retry: (() -> Void)?
    var accessibilityText: String?
    var editingTarget: MediaAlternativeTarget?

    @State private var viewer: PaeoniaImageViewerSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let image {
                filled(image)
                    .transition(reduceMotion || preview == nil ? .opacity : AnyTransition(.blurReplace))
            } else if failed {
                ViewThatFits(in: .vertical) {
                    failure.fixedSize(horizontal: false, vertical: true)
                    ScrollView { failure }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                }
            } else if let preview {
                blurred(preview)
                    .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
            } else {
                GameLoadingIndicator()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if image != nil || (!failed && accessibilityText != nil) {
                GuessMySpotPhotoDescriptionReader(
                    text: accessibilityText, editingTarget: editingTarget, isIconOnly: true
                )
                .foregroundStyle(.paeoniaAccentPrimary)
                .background(.paeoniaBackgroundPrimary, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
                .padding(PaeoniaSpacing.space8)
            }
        }
        // The photo sharpening out of the preview takes its time.
        .animation(reduceMotion ? nil : preview == nil ? PaeoniaMotion.stateChange
                   : PaeoniaMotion.meaningfulMoment, value: image == nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment, value: preview)
        .paeoniaImageViewer(selection: $viewer)
    }

    private var failure: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(.guessMySpotGuessPhotoFailed)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: PaeoniaSpacing.space8) {
                if let retry {
                    Button(action: retry) {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                    .accessibilityIdentifier("guessMySpot.photo.retry")
                }
                GuessMySpotPhotoDescriptionReader(
                    text: accessibilityText, editingTarget: editingTarget, isIconOnly: true
                )
                .foregroundStyle(.paeoniaAccentPrimary)
            }
        }
        .padding(PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity)
    }

    private func blurred(_ preview: UIImage) -> some View {
        Color.clear
            .overlay {
                Image(uiImage: preview)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
                    .blur(radius: 16, opaque: true)
            }
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(Text(.guessMySpotPhotoPreviewA11Y))
            .accessibilityAddTraits(.isImage)
    }

    private func filled(_ image: UIImage) -> some View {
        // The photo fills a clear box, so its overflow is cut at the pane's edge.
        Color.clear
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    // The clip cuts only the drawing. The filled image would still take
                    // touches past the pane, over the map. The box takes the taps.
                    .allowsHitTesting(false)
                    .accessibilityIgnoresInvertColors()
                    .accessibilityHidden(true)
            }
            .clipped()
            .contentShape(.rect)
            .onTapGesture {
                present(image)
            }
            // The pane is too small to zoom in, so a pinch outward opens the viewer
            // to zoom there. Pinching inward does nothing.
            .gesture(
                MagnifyGesture().onChanged { value in
                    guard value.magnification > 1.05, viewer == nil else { return }
                    present(image)
                }
            )
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: PhotoDescription.label(accessibilityText)))
            .accessibilityAddTraits([.isImage, .isButton])
            .accessibilityIdentifier("guessMySpot.photo.open")
    }

    private func present(_ image: UIImage) {
        let item = PaeoniaImageViewerItem(image: image, accessibilityText: accessibilityText)
        viewer = PaeoniaImageViewerSelection(items: [item], initialItemID: item.id)
    }
}
