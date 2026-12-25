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
/// another app, is a small picture at the bottom in the middle that opens to say them, and closes again
/// (`CallPictureInPicturePlace`). While the partner waits in a game for this person's turn, it says
/// so and stays open. A photo the partner takes, or a screenshot of this person's shared
/// screen, flashes the window white and shows a badge in the top corner while the call's notice lasts.
/// While the call rings, connects or reconnects, it says so instead of anything else, and stays open. A
/// muted partner wears a microphone badge in the top leading corner. While this phone sleeps, the window
/// is dark and says nothing.
struct CallPictureInPictureOverlay: View, Equatable {
    var assetID: UUID?
    var name = ""
    var showsPhoto = false
    var showsCameraOff = false
    /// "Calling…", "Connecting…" or "Reconnecting…", or nil while the call is under way.
    var status: String?
    var isPartnerMuted = false
    /// Sleep mode is on here (`CallSleep.isAsleepHere`).
    var isSleeping = false
    private var presence = CallPictureInPicturePresence()
    /// What the partner opened from Together is newer than where they are. Moving somewhere else
    /// makes the place the news again.
    private var saysTogether = false
    private var capture: CallCapture?
    /// Goes up for each capture, so the window flashes once for each.
    private var flashes = 0

    /// The overlay is laid out with this short side whatever size the window has, and scaled to the
    /// window as a picture is, so it looks the same in every window. It fits "På samtaleskjermen" with
    /// its picture on one line inside the corner inset of the smallest window, about 106 points wide.
    static let canvasSide: CGFloat = 180

    var body: some View {
        if isSleeping {
            // As dark as the sleep screen, which covers the partner's video at the same strength.
            Color.black.opacity(showsPhoto ? 1 : 0.7)
                .accessibilityHidden(true)
        } else {
            GeometryReader { proxy in
                let scale = max(min(proxy.size.width, proxy.size.height), 1) / Self.canvasSide
                content(inset: Self.cornerInset / scale)
                    .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
                    .scaleEffect(scale, anchor: .topLeading)
            }
            .overlay { CallPhotoFlash(count: flashes) }
            .accessibilityHidden(true)
        }
    }

    private func content(inset: CGFloat) -> some View {
        ZStack {
            if showsPhoto {
                photo(size: Self.canvasSide * 0.42)
                    .padding(.horizontal, Self.canvasSide * 0.08)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { background }
            } else if let caption {
                CallPictureInPicturePlace(
                    caption: caption, staysOpen: status != nil || presence.typing != nil || presence.yourTurn != nil,
                    place: presence.place, isAway: presence.isAway
                )
                .padding(inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if let capture {
                badge(capture == .photo ? "camera.shutter.button" : "camera.viewfinder")
                    .padding(inset)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if isPartnerMuted {
                badge("mic.slash.fill")
                    .padding(inset)
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.buttonPress, value: capture)
        .animation(PaeoniaMotion.buttonPress, value: isPartnerMuted)
    }

    /// The same circle as the place's closed badge.
    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(width: 24, height: 24)
            .background(.paeoniaSurfacePrimary, in: Circle())
            .accessibilityHidden(true)
    }

    /// A photo or a screenshot by the partner flashes the window once and shows its badge. Any other
    /// notice, or none, takes the badge away.
    mutating func showCapture(_ notice: CallPhotoNotice?) {
        capture = if case let .partnerCaptured(capture) = notice { capture } else { nil }
        if capture != nil { flashes += 1 }
    }

    /// How far a badge keeps from the window's edges in the window's own points, so it stays inside the
    /// round corner, which scaling does not change. On an iPhone the corner of the smallest window is
    /// about 28 points round, which a 4-point inset let the badge cross. 8 points clears a corner up to
    /// about 39 points round.
    static let cornerInset = PaeoniaSpacing.space8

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
        if let status { return CallPictureInPictureCaption(status) }
        if let callout { return CallPictureInPictureCaption(callout.title(partnerName: name)) }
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

    private func photo(size: CGFloat) -> some View {
        VStack(spacing: size * 0.14) {
            PaeoniaProfilePhotoAvatar(mediaAssetID: assetID, name: name, tint: .paeoniaPartner, size: size)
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
                Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartner, by: 0.34),
                Color.paeoniaBackgroundPrimary,
                Color.paeoniaBackgroundPrimary.mix(with: .paeoniaMe, by: 0.26),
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
/// to both sides to say what the window says, such as "Mind Meld", as the avatar's notice does, and
/// closes to the picture after a few seconds. It opens when Picture in Picture shows and each time the words
/// change, and stays open while `staysOpen`, as the avatar does while the partner types.
private struct CallPictureInPicturePlace: View {
    let caption: CallPictureInPictureCaption
    let staysOpen: Bool
    let place: AppPlace?
    let isAway: Bool

    private struct Presentation: Equatable {
        let caption: CallPictureInPictureCaption
        let staysOpen: Bool
    }

    @State private var isOpen = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isGame: Bool {
        if case .game = place { true } else { false }
    }

    private var hasPicture: Bool {
        place != nil || isAway
    }

    /// Every badge is this tall, open or closed, and as wide while closed.
    private let side: CGFloat = 24

    var body: some View {
        // The picture stays one view, open or closed, so it slides to the middle as the words fold away.
        HStack(spacing: PaeoniaSpacing.space4) {
            if isOpen {
                // The window can be narrower than the status, so the words take the short ones before
                // they shrink, and never grow a second line.
                ViewThatFits(in: .horizontal) {
                    words(caption.full)
                    words(caption.short)
                    words(caption.short, shrinks: true)
                }
                .padding(.leading, PaeoniaSpacing.space8)
                .padding(.trailing, hasPicture ? 0 : PaeoniaSpacing.space8)
                .transition(reduceMotion ? .opacity : Self.wordsTransition)
            }
            // Open, as far from the round end as the words are from the other.
            picture.padding(.trailing, isOpen && hasPicture ? PaeoniaSpacing.space4 : 0)
        }
        .frame(height: side)
        // A game's picture reads on any video, so it needs the backing only while the words show.
        .background(.paeoniaSurfacePrimary.opacity(isOpen || !isGame ? 1 : 0), in: Capsule())
        // The words show and hide inside the capsule as it grows and shrinks.
        .clipShape(Capsule())
        .task(id: Presentation(caption: caption, staysOpen: staysOpen)) {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.panelSlide) { isOpen = true }
            guard !staysOpen else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.panelSlide) { isOpen = false }
        }
    }

    /// The words stay put while the picture slides past them, so they come in once the picture is
    /// nearly there and go before it reaches them.
    private static let wordsTransition = AnyTransition.asymmetric(
        insertion: .opacity.animation(PaeoniaMotion.buttonPress.delay(0.08)),
        removal: .opacity.animation(PaeoniaMotion.pressDown)
    )

    private func words(_ text: String, shrinks: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(1)
            .minimumScaleFactor(shrinks ? 0.7 : 1)
            .fixedSize(horizontal: !shrinks, vertical: false)
    }

    /// Closed, the badge is a circle round it, and a game's square picture is smaller to keep clear of
    /// the edge.
    @ViewBuilder
    private var picture: some View {
        if let place {
            PresencePlaceIcon(place: place, side: isGame ? 16 : 20)
                .frame(width: side, height: side)
        } else if isAway {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}
