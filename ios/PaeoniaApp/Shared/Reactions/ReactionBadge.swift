import SwiftUI

/// The emoji reactions on something, in a small capsule. The same emoji from both people
/// shows once with a 2. It takes no taps, so the thing under it keeps them.
struct ReactionBadge: View {
    enum Style {
        /// A small tag that overlaps the corner of a card or a chat bubble, ringed in the
        /// background color so it stands apart from what it covers.
        case tag
        /// Glass as tall as the reaction button beside it, and round while it holds one emoji.
        case control
    }

    let reactions: [EmojiReaction]
    let participants: ReactionParticipants
    var style: Style = .tag

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `PaeoniaGlassCircleButtonStyle`'s face, so the badge matches the button next to it.
    private static let controlHeight: CGFloat = 32

    var body: some View {
        styled(HStack(spacing: 2) {
            ForEach(emojiCounts, id: \.emoji) { item in
                Text(verbatim: item.emoji)
                    .font(style == .control ? .callout : PaeoniaTypography.body)
                    .lineLimit(1)
                    .fixedSize()
                    .transition(.paeoniaPop)
                if item.count > 1 {
                    Text(item.count, format: .number)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextSecondary)
                        .contentTransition(.numericText(value: Double(item.count)))
                        .transition(.paeoniaPop)
                }
            }
        })
        // A reaction that changes while the badge shows pops its emoji in or out, and the
        // capsule grows or shrinks around it.
        .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: reactions)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
    }

    @ViewBuilder
    private func styled(_ content: some View) -> some View {
        switch style {
        case .tag:
            content
                .padding(.horizontal, PaeoniaSpacing.space8)
                .padding(.vertical, 2)
                .background(.paeoniaSurfaceSecondary, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.paeoniaBackgroundPrimary, lineWidth: 2))
        case .control:
            content
                .padding(.horizontal, emojiCounts.count > 1 ? PaeoniaSpacing.space8 : 0)
                .frame(minWidth: Self.controlHeight, minHeight: Self.controlHeight)
                .glassEffect(.regular, in: Capsule())
        }
    }

    private var emojiCounts: [(emoji: String, count: Int)] {
        var counts: [(emoji: String, count: Int)] = []
        for reaction in reactions {
            if let index = counts.firstIndex(where: { $0.emoji == reaction.emoji }) {
                counts[index].count += 1
            } else {
                counts.append((reaction.emoji, 1))
            }
        }
        return counts
    }

    private var label: String {
        reactions.map { reaction in
            reaction.userID == participants.currentUserID
                ? String(localized: .reactionsYou(reaction.emoji))
                : String(localized: .reactionsPartner(participants.partnerName, reaction.emoji))
        }.joined(separator: ", ")
    }
}

/// The reactions on `target` from `ReactionStore`, as a `ReactionBadge`. Nothing when there
/// are none, and nothing where no store is in the environment, such as a preview.
struct StoredReactionBadge: View {
    let target: ReactionTarget
    var style: ReactionBadge.Style = .tag
    @Environment(ReactionStore.self) private var store: ReactionStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let store {
            let reactions = store.reactions(on: target)
            // A Group, not a stack, so the empty badge takes no spacing in the caller's stack.
            Group {
                if !reactions.isEmpty {
                    ReactionBadge(reactions: reactions, participants: store.participants, style: style)
                        .clearsDeliveredReactions(on: store.partnerReaction(on: target) == nil ? nil : target)
                        .transition(.paeoniaPop)
                }
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: reactions.isEmpty)
        }
    }
}
