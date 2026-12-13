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
    /// Where the pill gets less width than its words need, the icon keeps the first line and the rest
    /// wraps under it.
    var wraps = false

    /// The clear room above and below the capsule that makes a one-line pill's tap target 44 points tall,
    /// the smallest Apple's guidelines allow. Every pill has exactly this much, so whatever lines one up
    /// lines up its capsule.
    nonisolated static let tapMargin: CGFloat = 8
    /// The capsule's height under the floating picture.
    nonisolated static let height: CGFloat = 28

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
        lines
            // The inset one line gets from the pill's height, so wrapped words keep it too.
            .padding(.vertical, (PaeoniaSpacing.space4 + PaeoniaSpacing.space2) * scale)
            // An icon has no backing of its own, so it needs room from the capsule's round end too, less
            // than words because a symbol's frame already has some.
            .padding(.leading, (hasIcon ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) * scale)
            .padding(.trailing, PaeoniaSpacing.space12 * scale)
            .frame(minHeight: Self.height * scale)
            // As round as a one-line capsule, so a wrapped pill keeps its ends.
            .paeoniaGlassEffect(
                .regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong)).interactive(open != nil),
                in: .rect(cornerRadius: Self.height * scale / 2)
            )
            .padding(.vertical, Self.tapMargin)
            .contentShape(.rect)
    }

    /// One line, or where it wraps, as many words as fit beside the icon and the rest under them. One
    /// `Text` would wrap under the icon's column and leave the room beside the icon for one short word.
    @ViewBuilder
    private var lines: some View {
        if wraps {
            let parts = title.split(separator: " ").map(String.init)
            ViewThatFits(in: .horizontal) {
                ForEach(Array(stride(from: parts.count, through: hasIcon ? 0 : 1, by: -1)), id: \.self) { count in
                    VStack(spacing: 0) {
                        firstLine(parts.prefix(count).joined(separator: " "))
                        if count < parts.count {
                            words(parts.dropFirst(count).joined(separator: " "))
                                .fixedSize(horizontal: false, vertical: true)
                                // So the split is judged by its first line alone, and the rest wraps.
                                .frame(idealWidth: 0)
                        }
                    }
                    // Wrapped, it takes all the width it gets, so its edges line up with what sets that width.
                    .frame(maxWidth: count < parts.count ? .infinity : nil)
                }
            }
        } else {
            firstLine(title)
        }
    }

    @ViewBuilder
    private func firstLine(_ text: String) -> some View {
        if text.isEmpty {
            icon
        } else {
            HStack(spacing: PaeoniaSpacing.space4 * scale) {
                // Taller than a line of words, so it takes no height of its own and every line stays as
                // tall as the next.
                if hasIcon {
                    icon.frame(height: 0)
                }
                // A place's name is short, so one line fits it whole, also while the pill's width animates.
                words(text).fixedSize()
            }
        }
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
    }

    private var title: String { content.title }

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

extension PresencePlacePill.Content {
    /// The words a pill or the call's status line says.
    var title: String {
        switch self {
        case let .place(_, title): title
        case .withYou: String(localized: .presenceStatusWithYou)
        case .notInApp: String(localized: .presencePlaceNotInApp)
        }
    }
}
