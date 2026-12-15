import SwiftUI
import UIKit

/// The width of the widget-shaped photo, close to a small widget on an iPhone Home Screen.
private let widgetPhotoWidth: CGFloat = 200

/// A photo in the shape of a small Home Screen widget, the way the partner sees it.
struct WidgetPhotoFrame: View {
    let image: UIImage?
    var isLoading = false

    var body: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius24, style: .continuous)
            .fill(.paeoniaSurfaceSecondary)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                        .transition(.opacity)
                } else if isLoading {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius24, style: .continuous)
                    .strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: widgetPhotoWidth)
            .accessibilityHidden(true)
    }
}

/// An empty widget, drawn where a photo will go, so the person sees what they fill.
/// A compact one sits beside a line of text, for a photo only the partner can add.
struct WidgetPhotoPlaceholder: View {
    let systemImage: String
    var isCompact = false

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title3) private var compactIconSize: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var compactWidth: CGFloat = 76

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: isCompact ? PaeoniaRadius.radius16 : PaeoniaRadius.radius24,
            style: .continuous
        )
        shape
            .fill(.paeoniaAccentPrimary.paeoniaShade(.faint))
            .overlay {
                shape.strokeBorder(
                    .paeoniaAccentPrimary.paeoniaShade(.medium),
                    style: StrokeStyle(lineWidth: PaeoniaRadius.strokeEmphasis, dash: isCompact ? [4, 4] : [6, 6])
                )
            }
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: isCompact ? compactIconSize : iconSize, weight: .semibold))
                    .foregroundStyle(.paeoniaAccentPrimary)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: isCompact ? compactWidth : widgetPhotoWidth)
            .accessibilityHidden(true)
    }
}

/// One of the two widgets on the screen, as a card with its title on top.
struct WidgetPhotoCard<Content: View>: View {
    let title: Text
    @ViewBuilder let content: Content

    var body: some View {
        PaeoniaCard(padding: PaeoniaSpacing.space20, surface: .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                title
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                content
            }
        }
    }
}

extension EnvironmentValues {
    /// Where the photo screen reads widget photos. Scenarios give it generated pictures.
    @Entry var widgetPhotoImageProvider: (any MemoryMediaImageProviding)? = MemoryMediaImageProviderFactory.shared
}

/// The photo and its actions share one load. Save can only offer the picture on screen.
struct WidgetPhotoAssetImage<Actions: View>: View {
    let mediaAssetID: UUID
    let senderID: UUID?
    let label: Text
    /// The photo this phone just sent, which needs no download.
    var sentImage: UIImage?
    @ViewBuilder var actions: (UIImage?) -> Actions

    @State private var load = ImageLoad<UUID>.loading
    @State private var retry = 0
    @Environment(\.widgetPhotoImageProvider) private var provider

    private struct Request: Equatable {
        let assetID: UUID
        let retry: Int
    }

    var body: some View {
        let image = sentImage ?? load.image(for: mediaAssetID)
        let failed = load.hasFailed(for: mediaAssetID) && image == nil
        VStack(spacing: PaeoniaSpacing.space16) {
            WidgetPhotoFrame(image: image, isLoading: !failed && image == nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(image != nil ? label : Text(.commonLoading))
                .accessibilityAddTraits(image != nil ? .isImage : [])
                .accessibilityHidden(failed)
                .overlay {
                    if failed {
                        Button { retry += 1 } label: {
                            Label {
                                Text(.commonTryAgain)
                            } icon: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(PaeoniaQuietButtonStyle())
                        .accessibilityHint(Text(.memoriesPhotoRetryHint))
                    }
                }
                .animation(PaeoniaMotion.stateChange, value: image != nil)
                .animation(PaeoniaMotion.stateChange, value: failed)
            actions(image)
        }
        .frame(maxWidth: .infinity)
        .task(id: Request(assetID: mediaAssetID, retry: retry)) {
            guard image == nil else { return }
            load = .loading
            var decoded: UIImage?
            let context = MediaReadContext(.widgetPhoto, authorID: senderID)
            if let data = await provider?.imageData(for: mediaAssetID, context: context), !Task.isCancelled {
                decoded = await MemoryImageDecoding.downsample(
                    data, maxPixelSize: MemoryImageDecoding.uploadedPhotoMaxPixelSize
                )
            }
            guard !Task.isCancelled else { return }
            load = ImageLoad(decoded, for: mediaAssetID)
        }
    }
}

/// A line of text in a card. A problem shows in the error color with a warning symbol.
struct WidgetPhotoNote: View {
    let text: Text
    var isProblem = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
            if isProblem {
                Image(systemName: "exclamationmark.circle.fill")
                    .accessibilityHidden(true)
            }
            text
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(isProblem ? Color.paeoniaErrorText : Color.paeoniaTextSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
