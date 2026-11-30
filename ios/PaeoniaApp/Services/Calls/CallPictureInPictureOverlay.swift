import SwiftUI

/// What Picture in Picture says about the partner: where they are in the app or that they are in
/// another app, the chat they type in, what they last opened from Together during the call, and
/// that it is this person's turn in the game they are in. Nil fields say nothing.
nonisolated struct CallPictureInPicturePresence: Equatable, Sendable {
    var partner: PartnerState?
    var together: CallTogetherNotice?
    /// The games where it is this person's turn.
    var yourTurnGames: Set<GameKind> = []

    var place: AppPlace? { partner?.presence?.place }
    var typing: ThreadChatSubject? { partner?.presence?.typing }

    /// The game the partner is in, while it is this person's turn there.
    var yourTurn: GameKind? {
        guard case let .game(kind) = place, yourTurnGames.contains(kind) else { return nil }
        return kind
    }

    var isAway: Bool {
        if case .away = partner { true } else { false }
    }
}

/// What Picture in Picture draws over the video: the partner's photo on the call screen's colors
/// while they show no video, with a camera-off symbol in a call with video, and what it says about
/// the partner. Over the photo the words sit under it. Over a video the place, or that the partner is in
/// another app, is a small picture in the corner that opens to say them, and closes again
/// (`CallPictureInPicturePlace`). While the partner waits in a game for this person's turn, it says
/// so and stays open. A photo the partner takes, or a screenshot of this person's shared
/// screen, flashes the window white and shows a badge in the top corner while the call's notice lasts.
struct CallPictureInPictureOverlay: View, Equatable {
    var assetID: UUID?
    var name = ""
    var showsPhoto = false
    var showsCameraOff = false
    private var presence = CallPictureInPicturePresence()
    /// What the partner opened from Together is newer than where they are. Moving somewhere else
    /// makes the place the news again.
    private var saysTogether = false
    private var capture: CallCapture?
    /// Goes up for each capture, so the window flashes once for each.
    private var flashes = 0

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let badgeScale = min(Self.badgeScale(side / 120), 1.3)
            content(side: side, badgeScale: badgeScale)
                .overlay(alignment: .topTrailing) {
                    if let capture {
                        captureBadge(capture, scale: badgeScale)
                            .padding(Self.cornerInset(badgeScale))
                            .transition(.opacity)
                    }
                }
                .animation(.smooth, value: capture)
        }
        .overlay { CallPhotoFlash(count: flashes) }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func content(side: CGFloat, badgeScale: CGFloat) -> some View {
        ZStack {
            if showsPhoto {
                photo(size: side * 0.42)
                    .padding(.horizontal, side * 0.08)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { background }
            } else if let caption {
                CallPictureInPicturePlace(
                    caption: caption, staysOpen: presence.typing != nil || presence.yourTurn != nil,
                    place: presence.place,
                    isAway: presence.isAway, badgeScale: badgeScale
                )
                .padding(Self.cornerInset(badgeScale))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The same circle as the place's closed badge.
    private func captureBadge(_ capture: CallCapture, scale: CGFloat) -> some View {
        Image(systemName: capture == .photo ? "camera.shutter.button" : "camera.viewfinder")
            .font(.system(size: 11 * scale, weight: .semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(width: 24 * scale, height: 24 * scale)
            .background(.paeoniaSurfacePrimary, in: Circle())
            .accessibilityHidden(true)
    }

    /// A photo or a screenshot by the partner flashes the window once and shows its badge. Any other
    /// notice, or none, takes the badge away.
    mutating func showCapture(_ notice: CallPhotoNotice?) {
        capture = if case let .partnerCaptured(capture) = notice { capture } else { nil }
        if capture != nil { flashes += 1 }
    }

    /// How far a badge keeps from the window's edges, so it stays inside the round corner. On an
    /// iPhone the corner of the smallest window is about 28 points round, which a 4-point inset let
    /// the badge cross. 8 points clears a corner up to about 39 points round.
    static func cornerInset(_ badgeScale: CGFloat) -> CGFloat {
        PaeoniaSpacing.space8 * badgeScale
    }

    /// The newest of what the partner does, which the window says instead of the place: typing for
    /// as long as it lasts, that it is this person's turn in the game the partner waits in, or what
    /// they opened from Together until they move.
    var callout: PresenceCallout? {
        if let chat = presence.typing { return .typing(chat) }
        if let kind = presence.yourTurn { return .game(kind, .yourTurn) }
        return saysTogether ? presence.together.map(PresenceCallout.together) : nil
    }

    /// The callout, or else where the partner is, such as "On the call screen", or that they are in
    /// another app. A place also has the call pill's short words, such as "The call", for a window
    /// too narrow for the whole status.
    private var caption: CallPictureInPictureCaption? {
        if let callout { return CallPictureInPictureCaption(callout.title) }
        if presence.isAway { return CallPictureInPictureCaption(String(localized: .presencePlaceNotInApp)) }
        return presence.place.map { CallPictureInPictureCaption(String(localized: $0.status), short: $0.pillTitle()) }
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
                .grayscale(presence.isAway ? 1 : 0)
                .opacity(presence.isAway ? 0.6 : 1)
            if let caption {
                Text(caption.full)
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

/// What Picture in Picture says, in full and in the fewest words.
private struct CallPictureInPictureCaption: Equatable {
    let full: String
    let short: String

    init(_ full: String, short: String? = nil) {
        self.full = full
        self.short = short ?? full
    }
}

/// The partner's place, or that they are in another app, as a small picture over their video, which opens
/// toward the middle to say what the window says, such as "Mind Meld", as the avatar's notice does, and
/// closes to the picture after a few seconds. It opens when Picture in Picture shows and each time the words
/// change, and stays open while `staysOpen`, as the avatar does while the partner types.
private struct CallPictureInPicturePlace: View {
    let caption: CallPictureInPictureCaption
    let staysOpen: Bool
    let place: AppPlace?
    let isAway: Bool
    let badgeScale: CGFloat

    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isGame: Bool {
        if case .game = place { true } else { false }
    }

    private var hasPicture: Bool {
        place != nil || isAway
    }

    /// Every badge is this tall, open or closed, and as wide while closed.
    private var side: CGFloat { 24 * badgeScale }

    var body: some View {
        Group {
            if isOpen {
                // The window can be narrower than the status or even a game's name, so the words drop
                // the picture, then take the short words, before they shrink, and never grow a second line.
                ViewThatFits(in: .horizontal) {
                    words(caption.full, withPicture: true)
                    words(caption.full, withPicture: false)
                    words(caption.short, withPicture: true)
                    words(caption.short, withPicture: false)
                    words(caption.short, withPicture: false, shrinks: true)
                }
                .transition(.opacity)
            } else {
                picture
            }
        }
        .frame(height: side)
        // A game's picture reads on any video, so it needs the backing only while the words show.
        .background(.paeoniaSurfacePrimary.opacity(isOpen || !isGame ? 1 : 0), in: Capsule())
        .task(id: caption) {
            withAnimation(reduceMotion ? nil : .smooth) { isOpen = true }
            guard !staysOpen else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth) { isOpen = false }
        }
    }

    private func words(_ text: String, withPicture: Bool, shrinks: Bool = false) -> some View {
        HStack(spacing: PaeoniaSpacing.space4 * badgeScale) {
            Text(text)
                .font(.system(size: 11 * badgeScale, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(shrinks ? 0.7 : 1)
                .fixedSize(horizontal: !shrinks, vertical: false)
                .padding(.leading, PaeoniaSpacing.space8 * badgeScale)
            if withPicture {
                // As far from the round end as the words are from the other.
                picture.padding(.trailing, PaeoniaSpacing.space4 * badgeScale)
            }
        }
        .padding(.trailing, withPicture && hasPicture ? 0 : PaeoniaSpacing.space8 * badgeScale)
    }

    /// Closed, the badge is a circle round it, and a game's square picture is smaller to keep clear of
    /// the edge.
    @ViewBuilder
    private var picture: some View {
        if let place {
            PresencePlaceIcon(place: place, side: (isGame ? 16 : 20) * badgeScale)
                .frame(width: side, height: side)
        } else if isAway {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 11 * badgeScale, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}
