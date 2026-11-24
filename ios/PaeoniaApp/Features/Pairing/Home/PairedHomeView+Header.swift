import SwiftUI

/// The mark, the call button and the Just us button, in the navigation bar or in the header Home draws itself.
extension PairedHomeView {
    /// The brand mark and the buttons at the corners, and both partners with their stories
    /// in the middle. The note bubbles over the avatars rise up beside the mark and the
    /// buttons, so the row uses the space a navigation bar would leave empty.
    var homeHeader: some View {
        // The avatars and their note bubbles sit below the bar, where the map layout puts
        // its row of avatars, so they keep their place when one layout fades into the other.
        VStack(spacing: PaeoniaSpacing.space12 + PaeoniaSpacing.space8) {
            if drawsOwnHeader {
                markAndActionsRow()
            }
            if let stories, let storyPeople {
                HomeStoriesStrip(viewModel: stories, people: storyPeople)
            }
        }
    }

    /// The mark and the streak on the leading side, the call button and the Just us button on the
    /// trailing side, and `title` between them (`HeaderRowLayout`).
    func markAndActionsRow(title: some View = EmptyView()) -> some View {
        HeaderRowLayout(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: 0) {
                brandMark(height: Self.markHeight)
                if dailyChallengeStreak.isVisible {
                    // Flat beside the mark, with a dot between them so the flame doesn't read as
                    // part of the logo. The label pads its own sides, so the dot pads only its left.
                    Group {
                        Circle()
                            .fill(.paeoniaTextSecondary)
                            .frame(width: 4, height: 4)
                            .padding(.leading, PaeoniaSpacing.space8)
                            .accessibilityHidden(true)
                        DailyStreakToolbarLabel(state: dailyChallengeStreak, onTap: onTapStreak)
                    }
                    // Fades in once the streak is known instead of popping in.
                    .transition(.opacity)
                }
            }
            title
            GlassEffectContainer {
                HStack {
                    // Calls the partner, on the side of the row nearest their avatar.
                    CallButton()
                        .glassEffect(.regular.interactive(), in: Circle())
                    JustUsButton(action: onOpenJustUs)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
            }
        }
        .frame(height: Self.headerBarHeight)
        // The cards' screen padding is wider than a navigation bar's edge inset, so the mark and
        // the buttons sit where the other tabs' bars put their items.
        .navigationBarEdgeInset(alreadyPadded: PaeoniaSpacing.screenHorizontalPadding)
        // In an iPad window the close and resize controls sit in the top leading corner,
        // where the mark would be. The row starts after them, as a navigation bar's items do.
        .containerCornerOffset(.leading, sizeToFit: true)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: dailyChallengeStreak.isVisible)
    }

    /// The height of a navigation bar's row, so the mark and the buttons sit where a bar
    /// would put them.
    private static let headerBarHeight = PaeoniaSpacing.compactButtonHeight
    /// The mark's frame in the navigation bar, which draws it a little smaller.
    private static let barMarkHeight: CGFloat = 28
    /// The size the navigation bar drew the mark at, for the header Home draws itself.
    private static let markHeight: CGFloat = 22

    @ToolbarContentBuilder
    var barItems: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            brandMark(height: Self.barMarkHeight)
        }
        // The mark is the brand, not a control, so keep it free of the
        // system's Liquid Glass capsule and let it sit flat on the bar.
        .sharedBackgroundVisibility(.hidden)

        if dailyChallengeStreak.isVisible {
            ToolbarItem(placement: .topBarLeading) {
                DailyStreakToolbarLabel(state: dailyChallengeStreak, onTap: onTapStreak)
            }
            // Flat beside the mark, as on the iPhone's header.
            .sharedBackgroundVisibility(.hidden)
        }

        ToolbarItem(placement: .topBarTrailing) {
            CallButton()
        }

        ToolbarItem(placement: .topBarTrailing) {
            JustUsButton(action: onOpenJustUs)
        }
    }

    private func brandMark(height: CGFloat) -> some View {
        Image(.paeoniaMark)
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// Three views: the leading side, the title and the trailing side. The sides keep their
/// natural sizes at the row's ends. The title sits in the middle of the row, and moves
/// toward the other side when one side would reach it, as a long streak does on a
/// narrow phone. It gets only the room between the sides.
private struct HeaderRowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? 0, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void) {
        guard subviews.count == 3 else { return }
        let leading = subviews[0], title = subviews[1], trailing = subviews[2]
        let leadingWidth = leading.sizeThatFits(.unspecified).width
        let trailingWidth = trailing.sizeThatFits(.unspecified).width
        leading.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        trailing.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)

        let start = bounds.minX + leadingWidth + spacing
        let end = bounds.maxX - trailingWidth - spacing
        let room = max(0, end - start)
        let titleWidth = min(title.sizeThatFits(ProposedViewSize(width: room, height: bounds.height)).width, room)
        let centered = bounds.midX - titleWidth / 2
        let x = min(max(centered, start), end - titleWidth)
        title.place(
            at: CGPoint(x: x, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: titleWidth, height: bounds.height)
        )
    }
}
