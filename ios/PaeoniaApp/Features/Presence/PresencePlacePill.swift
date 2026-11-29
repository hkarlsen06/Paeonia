import SwiftUI

/// The pill under the partner's face that says where they are: under their floating picture, the
/// call's bubble, the call's video window and on the full call screen. A tap goes there.
struct PresencePlacePill: View {
    nonisolated enum Content: Equatable, Sendable {
        /// Somewhere this person is not. A tap goes there.
        case place(AppPlace, title: String)
        /// On the full call screen, while this person has it open too.
        case withYou
        /// Out of Paeonia during a call, where no picture of theirs turns gray.
        case notInApp
    }

    let content: Content
    /// Nil for a pill that is only words.
    var open: (() -> Void)?
    /// How much bigger than under the floating picture it draws, for a bigger face.
    var scale: CGFloat = 1
    /// The words wrap to a second line where the pill gets less width than they need.
    var wraps = false

    /// The clear room above and below the capsule that makes its tap target 44 points tall, the
    /// smallest Apple's guidelines allow.
    static let tapMargin: CGFloat = 8
    /// The capsule's height under the floating picture.
    static let height: CGFloat = 28

    var body: some View {
        Group {
            if let open {
                Button(action: open) { label }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(.presencePillAccessibilityHint))
            } else {
                label.accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier("presence.pill")
    }

    private var label: some View {
        HStack(spacing: PaeoniaSpacing.space4 * scale) {
            icon
            // A place's name is short, so the pill always fits it whole, also while its width animates.
            Text(verbatim: title)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(wraps ? 2 : 1)
                .fixedSize(horizontal: !wraps, vertical: true)
                // The inset one line gets from the pill's height, so wrapped words keep it too.
                .padding(.vertical, (PaeoniaSpacing.space4 + PaeoniaSpacing.space2) * scale)
        }
        // An icon has no backing of its own, so it needs room from the capsule's round end too, less
        // than words because a symbol's frame already has some.
        .padding(.leading, (hasIcon ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) * scale)
        .padding(.trailing, PaeoniaSpacing.space12 * scale)
        .frame(minHeight: Self.height * scale)
        // As round as a one-line capsule, so a wrapped pill keeps its ends.
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Self.height * scale / 2))
        .frame(minHeight: Self.height + 2 * Self.tapMargin)
        .contentShape(.rect)
    }

    private var title: String {
        switch content {
        case let .place(_, title): title
        case .withYou: String(localized: .presenceStatusWithYou)
        case .notInApp: String(localized: .presencePlaceNotInApp)
        }
    }

    private var hasIcon: Bool {
        content != .notInApp
    }

    @ViewBuilder
    private var icon: some View {
        switch content {
        case let .place(place, _):
            PresencePlaceIcon(place: place, side: 20 * scale)
        case .withYou:
            Image(systemName: "heart.fill")
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundStyle(.paeoniaPresence)
                .frame(width: 20 * scale, height: 20 * scale)
                .accessibilityHidden(true)
        case .notInApp:
            EmptyView()
        }
    }
}

/// A place as a small picture: the game's picture, or a symbol for the drawing, a chat or a tab.
struct PresencePlaceIcon: View {
    let place: AppPlace
    let side: CGFloat

    var body: some View {
        if case let .game(kind) = place {
            PaeoniaBannerGameIcon(kind: kind)
                .frame(width: side, height: side)
        } else {
            Image(systemName: symbol)
                .font(.system(size: side * 0.55, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }

    private var symbol: String {
        switch place {
        case let .tab(tab): tab.systemImage
        case .game: "gamecontroller.fill"
        case .drawing: "pencil"
        case .chat: "bubble.left.fill"
        case .topic: "text.bubble.fill"
        case .memory: "photo.fill"
        case .round: "text.bubble.fill"
        case .todaysQuestion: "bubble.left.and.bubble.right.fill"
        case .call: "phone.fill"
        }
    }
}
