import SwiftUI
import UIKit

/// A photo in the shape of a small Home Screen widget, the way the partner sees it.
struct WidgetPhotoFrame: View {
    let image: UIImage?
    var isLoading = false

    var body: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius24, style: .continuous)
            .fill(.paeoniaSurfacePrimary)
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
                    .stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 260)
            .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// Where the photo screen reads widget photos. Scenarios give it generated pictures.
    @Entry var widgetPhotoImageProvider: (any MemoryMediaImageProviding)? = MemoryMediaImageProviderFactory.shared
}

/// A sent photo, read from the shared photo cache or downloaded once.
struct WidgetPhotoAssetImage: View {
    let mediaAssetID: UUID
    /// The photo this phone just sent, which needs no download.
    var sentImage: UIImage?
    var onLoad: (UIImage) -> Void = { _ in }

    @State private var image: UIImage?
    @Environment(\.widgetPhotoImageProvider) private var provider
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WidgetPhotoFrame(image: sentImage ?? image, isLoading: sentImage == nil && image == nil)
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: image == nil)
            .task(id: mediaAssetID) {
                if let sentImage {
                    onLoad(sentImage)
                    return
                }
                image = nil
                guard let data = await provider?.imageData(for: mediaAssetID),
                      let loaded = UIImage(data: data)
                else { return }
                image = loaded
                onLoad(loaded)
            }
    }
}

/// A plain line under a section, in the error color when it reports a problem.
struct WidgetPhotoNote: View {
    let text: Text
    var isProblem = false

    var body: some View {
        text
            .font(.subheadline)
            .foregroundStyle(isProblem ? Color.paeoniaErrorText : Color.paeoniaTextSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}
