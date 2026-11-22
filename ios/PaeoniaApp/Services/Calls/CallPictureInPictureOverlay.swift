import SwiftUI

/// What Picture in Picture says about the partner: where they are in the app, the chat they type
/// in, and what they last opened from Together during the call. Nil fields say nothing.
nonisolated struct CallPictureInPicturePresence: Equatable, Sendable {
    var place: PresencePlace?
    var typing: ThreadChatSubject?
    var together: CallTogetherNotice?
}

/// What Picture in Picture draws over the video: the partner's photo on the call screen's colors
/// while they show no video, with a camera-off symbol in a call with video, and what it says about
/// the partner. Over the photo the badge sits on its corner with the words under it. Over a video it
/// is a badge in the corner that opens to say them, and closes again (`CallPictureInPicturePlace`).
struct CallPictureInPictureOverlay: View, Equatable {
    var assetID: UUID?
    var name = ""
    var showsPhoto = false
    var showsCameraOff = false
    private var presence = CallPictureInPicturePresence()
    /// What the partner opened from Together is newer than where they are. Moving somewhere else
    /// makes the place the news again.
    private var saysTogether = false

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            if showsPhoto {
                photo(size: side * 0.42)
                    .padding(.horizontal, side * 0.08)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { background }
            } else if let caption {
                CallPictureInPicturePlace(
                    caption: caption, staysOpen: presence.typing != nil, place: presence.place,
                    badgeScale: min(Self.badgeScale(side / 120), 1.3)
                )
                .padding(PaeoniaSpacing.space8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .accessibilityHidden(true)
    }

    /// The newest of what the partner does, which the window says instead of the place: typing for
    /// as long as it lasts, or what they opened from Together until they move.
    var callout: PresenceCallout? {
        if let chat = presence.typing { return .typing(chat) }
        return saysTogether ? presence.together.map(PresenceCallout.together) : nil
    }

    /// The callout, or else where the partner is. Nil while they are only here.
    private var caption: String? {
        if let callout { return callout.title }
        guard let place = presence.place, place != .here else { return nil }
        return String(localized: place.title)
    }

    mutating func follow(_ next: CallPictureInPicturePresence) {
        if next.together != presence.together {
            saysTogether = next.together != nil
        } else if next.place != presence.place {
            saysTogether = false
        }
        presence = next
    }

    /// The badge grows with the window, never smaller than on the partner's avatar.
    static func badgeScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, 1), 1.8)
    }

    private func photo(size: CGFloat) -> some View {
        VStack(spacing: size * 0.14) {
            PaeoniaProfilePhotoAvatar(mediaAssetID: assetID, name: name, tint: .paeoniaPartnerTwo, size: size)
                .overlay(alignment: .bottomTrailing) {
                    if let place = presence.place {
                        let scale = Self.badgeScale(size / 50)
                        PresencePlaceBadge(place: place, scale: scale).offset(x: 4 * scale, y: 4 * scale)
                    }
                }
            if let caption {
                Text(caption)
                    .font(.system(size: max(12, size * 0.17), weight: .semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            if showsCameraOff {
                Image(systemName: "video.slash.fill")
                    .font(.system(size: size * 0.2, weight: .semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [
                Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartnerTwo, by: 0.34),
                Color.paeoniaBackgroundPrimary,
                Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartnerOne, by: 0.26),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// The partner's place badge over their video, which opens toward the middle to say what the window
/// says, such as "Playing Mind Meld", as the avatar's notice does, and closes to the badge after a few
/// seconds. It opens when Picture in Picture shows and each time the words change, and stays open
/// while `staysOpen`, as the avatar does while the partner types.
private struct CallPictureInPicturePlace: View {
    let caption: String
    let staysOpen: Bool
    let place: PresencePlace?
    let badgeScale: CGFloat

    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            if isOpen {
                // The window can be narrower than a game's name, so the words keep a small size
                // whatever the window's, and wrap instead of cutting off.
                Text(caption)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, PaeoniaSpacing.space8)
                    .padding(.trailing, hasBadge ? 0 : PaeoniaSpacing.space8)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .transition(.opacity)
            }
            if let place, hasBadge {
                PresencePlaceBadge(place: place, scale: badgeScale)
            }
        }
        .background(.paeoniaSurfacePrimary, in: RoundedRectangle(cornerRadius: 12 * badgeScale))
        .task(id: caption) {
            withAnimation(reduceMotion ? nil : .smooth) { isOpen = true }
            guard !staysOpen else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth) { isOpen = false }
        }
    }

    /// "Here now" has no badge, so the words close to nothing.
    private var hasBadge: Bool {
        place.map { $0 != .here } ?? false
    }
}
