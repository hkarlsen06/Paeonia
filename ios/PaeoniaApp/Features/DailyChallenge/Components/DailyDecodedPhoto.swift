import SwiftUI
import UIKit

/// Decodes photo bytes once, off the main thread, and hands the image to `content`.
/// A view body must not call `UIImage(data:)`, because it runs on every change. The
/// copy is capped at the size of a compressed daily photo.
struct DailyDecodedPhoto<Content: View, Failure: View>: View {
    // The camera and library controls stay mounted even without a selection.
    let data: Data?
    /// Keep the preview and its controls in place. Only the image is
    /// missing while a new set of bytes is being decoded.
    @ViewBuilder let content: (UIImage?) -> Content
    @ViewBuilder let failure: () -> Failure

    @State private var load = ImageLoad<Data>.loading

    var body: some View {
        Group {
            if let data, load.hasFailed(for: data) {
                failure()
            } else {
                content(data.flatMap { load.image(for: $0) })
            }
        }
        // The bytes themselves are the id. Comparing them is a fast memory compare,
        // and two different photos can share a size and a header.
        .task(id: data) {
            guard let data else {
                load = .loading
                return
            }
            let decoded = await MemoryImageDecoding.downsample(data, maxPixelSize: Int(ImageCompressor.maxDimension))
            guard !Task.isCancelled else { return }
            load = ImageLoad(decoded, for: data)
        }
    }
}
