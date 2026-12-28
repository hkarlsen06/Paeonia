import SwiftUI

/// The memory's photo is still blank paper as the form slides away. It comes up from two sides, in the two colors
/// of the couple's flower, and is whole where they meet.
struct MemoryDevelopingPhoto: View {
    let run: MemoryMomentRun
    let size: CGSize

    @State private var picture: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let picture {
                let grain = UIImage(resource: .homeNoteGrain)
                let speck = Image(uiImage: grain)
                TimelineView(.animation) { timeline in
                    let time = run.time(at: timeline.date)
                    Image(uiImage: picture)
                        .resizable()
                        .colorEffect(
                            ShaderLibrary.memoryDevelop(
                                .float2(size.width, size.height),
                                .float(MemoryMomentScore.share(time, of: MemoryMomentScore.Develop.span)),
                                .color(.paeoniaPaper), .color(PaeoniaPalette.pink), .color(PaeoniaPalette.lavender),
                                .float2(grain.size.width, grain.size.height), .image(speck)
                            )
                        )
                }
            } else {
                PaeoniaPaper(cornerRadius: 0)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .onAppear { picture = drawn() }
    }

    /// The first photo as the memory's screen shows it, so nothing shifts when the screen's own takes over.
    private func drawn() -> UIImage? {
        guard let photo = run.photos.first else { return nil }
        let renderer = ImageRenderer(content: MemoryMomentPhoto(photo: photo, size: size))
        renderer.scale = displayScale
        renderer.isOpaque = true
        return renderer.uiImage
    }
}

/// A photo the way the memory's screen fits it (`MemoryMediaImageView` with `letterboxes`).
struct MemoryMomentPhoto: View {
    let photo: UIImage
    let size: CGSize

    var body: some View {
        ZStack {
            if MediaFit.fills(photo.size, in: size) {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height)
            } else {
                MemoryMomentBackdrop(photo: photo, size: size)
                Image(uiImage: photo).resizable().scaledToFit()
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// The blurred copy behind a photo that shows whole.
struct MemoryMomentBackdrop: View {
    let photo: UIImage
    let size: CGSize

    var body: some View {
        Image(uiImage: photo)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .blur(radius: 40, opaque: true)
            .overlay(Color.paeoniaBackgroundPrimary.paeoniaShade(.medium))
            .clipped()
            .accessibilityHidden(true)
    }
}
