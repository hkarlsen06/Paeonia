import SwiftUI
import UIKit

struct PaeoniaProfilePhotoAvatar: View {
    let mediaAssetID: UUID?
    let ownerID: UUID?
    let name: String
    let tint: Color
    let size: CGFloat
    private let profilePhotoProvider: any ProfilePhotoImageProviding
    @Environment(\.profilePhotoImageProvider) private var environmentPhotoProvider

    @State private var profileImage: UIImage?
    @State private var loadedScope: Scope?

    private struct Scope: Hashable {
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
        profilePhotoProvider: (any ProfilePhotoImageProviding)? = nil
    ) {
        self.mediaAssetID = mediaAssetID
        self.ownerID = ownerID
        self.name = name
        self.tint = tint
        self.size = size
        self.profilePhotoProvider = profilePhotoProvider
            ?? ProfilePhotoImageProviderFactory.shared
            ?? EmptyProfilePhotoImageProvider()
        // A photo shown before is in the first frame, with no initials in between.
        if let cached = PaeoniaImageMemoryCache.image(for: mediaAssetID, ownerID: ownerID) {
            _profileImage = State(initialValue: cached)
            _loadedScope = State(initialValue: scope)
        }
    }

    var body: some View {
        ZStack {
            // Opaque backing so initials-only avatars don't let a map or photo show through.
            Circle()
                .fill(.paeoniaBackgroundSecondary)
                .overlay(Circle().fill(tint.paeoniaShade(.subtle)))

            if let profileImage, loadedScope == scope {
                Image(uiImage: profileImage)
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
        .animation(PaeoniaMotion.stateChange, value: profileImage != nil)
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
        if loadedScope != requested {
            profileImage = nil
            loadedScope = nil
        }

        // Initials show while a failed download is tried again.
        guard let image = await ProfilePhotoLoader.load(
            assetID: mediaAssetID, ownerID: ownerID,
            provider: environmentPhotoProvider ?? profilePhotoProvider
        ) else {
            return
        }

        guard requested == scope else { return }
        profileImage = image
        loadedScope = requested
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
