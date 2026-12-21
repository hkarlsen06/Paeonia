import SwiftUI
import UIKit

struct PaeoniaProfilePhotoAvatar: View {
    let mediaAssetID: UUID?
    let ownerID: UUID?
    let name: String
    let tint: Color
    let size: CGFloat
    private let profilePhotoProvider: any ProfilePhotoImageProviding
    private let handoff: Handoff?
    @Environment(\.profilePhotoImageProvider) private var environmentPhotoProvider

    @State private var photo: LoadedPhoto?

    /// Two windows can draw the same avatar in succession. Reuse the first
    /// window's decoded image only for the same request and cache generation.
    final class Handoff {
        fileprivate var photo: LoadedPhoto?
    }

    fileprivate struct LoadedPhoto {
        let scope: Scope
        let generation: PurgeableImageCache.Generation
        let image: UIImage
    }

    fileprivate struct Scope: Hashable {
        let mediaAssetID: UUID?
        let ownerID: UUID?
        let cacheID: UUID?
    }

    private var scope: Scope {
        let key = mediaAssetID.flatMap { ProfilePhotoRequest.current($0, ownerID: ownerID, encryption: .shared) }
        return Scope(mediaAssetID: mediaAssetID, ownerID: ownerID, cacheID: key?.cacheID)
    }

    init(
        mediaAssetID: UUID?,
        ownerID: UUID? = nil,
        name: String,
        tint: Color,
        size: CGFloat,
        profilePhotoProvider: (any ProfilePhotoImageProviding)? = nil,
        handoff: Handoff? = nil
    ) {
        self.mediaAssetID = mediaAssetID
        self.ownerID = ownerID
        self.name = name
        self.tint = tint
        self.size = size
        self.handoff = handoff
        self.profilePhotoProvider = profilePhotoProvider
            ?? ProfilePhotoImageProviderFactory.shared
            ?? EmptyProfilePhotoImageProvider()
        // A photo shown before is in the first frame, with no initials in between.
        if let cached = PaeoniaImageMemoryCache.image(for: mediaAssetID, ownerID: ownerID) {
            _photo = State(initialValue: LoadedPhoto(
                scope: scope, generation: PaeoniaImageMemoryCache.generation, image: cached))
        } else if let previous = handoff?.photo,
                  previous.scope == scope, previous.generation == PaeoniaImageMemoryCache.generation {
            _photo = State(initialValue: previous)
        }
    }

    var body: some View {
        ZStack {
            // Opaque backing so initials-only avatars don't let a map or photo show through.
            Circle()
                .fill(.paeoniaBackgroundSecondary)
                .overlay(Circle().fill(tint.paeoniaShade(.subtle)))

            if let photo, photo.scope == scope {
                Image(uiImage: photo.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                initials
            }

            Circle()
                .strokeBorder(tint.paeoniaShade(.dense), lineWidth: 1.5)
        }
        .frame(width: size, height: size)
        // The fetched photo fades in over the initials instead of snapping the
        // moment its download lands (cache hits resolve before the first frame,
        // so the common case still shows the photo immediately).
        .animation(PaeoniaMotion.stateChange, value: photo != nil)
        .accessibilityLabel(Text(name))
        .task(id: scope) { await loadProfileImage() }
    }

    private var initials: some View {
        Text(Self.initials(for: name))
            .font(.system(size: size * 0.33, weight: .semibold, design: .rounded))
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private func loadProfileImage() async {
        let requested = scope
        let generation = PaeoniaImageMemoryCache.generation
        if photo?.scope != requested { photo = nil }

        // Initials show while a failed download is tried again.
        guard let image = await ProfilePhotoLoader.load(
            assetID: mediaAssetID, ownerID: ownerID,
            provider: environmentPhotoProvider ?? profilePhotoProvider
        ) else {
            return
        }

        guard requested == scope, generation == PaeoniaImageMemoryCache.generation else { return }
        let loaded = LoadedPhoto(scope: requested, generation: generation, image: image)
        handoff?.photo = loaded
        photo = loaded
    }

    static func initials(for name: String) -> String {
        let parts = name
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first }

        if parts.isEmpty {
            return "?"
        }

        return parts.map { String($0).uppercased() }.joined()
    }
}

private struct EmptyProfilePhotoImageProvider: ProfilePhotoImageProviding {
    func profilePhotoData(for mediaAssetID: UUID?, ownerID _: UUID?) async -> Data? {
        await Task.yield()
        return nil
    }
}

extension EnvironmentValues {
    @Entry var profilePhotoImageProvider: (any ProfilePhotoImageProviding)?
}
