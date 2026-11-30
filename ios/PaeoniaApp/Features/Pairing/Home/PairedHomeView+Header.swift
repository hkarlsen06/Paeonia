import SwiftUI

/// The mark, the streak, the call button and the Just us button, in the navigation bar or in Home's own header.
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
                HomeStoriesStrip(
                    viewModel: stories, people: storyPeople, partnerLocationCapturedAt: partnerLocationCapturedAt
                )
            }
        }
    }

    /// When the partner's place on the map card was recorded, for the sheet about them.
    private var partnerLocationCapturedAt: Date? {
        guard case let .ready(_, partner, _) = locationMapState else { return nil }
        return partner.capturedAt
    }

    /// The mark on the leading side, the call button and the Just us button on the trailing side,
    /// and between them `place` (the distance on the map layout), a dot and the streak, centred on
    /// the row (`HeaderRowLayout`).
    func markAndActionsRow(place: AnyView? = nil) -> some View {
        HeaderRowLayout(spacing: PaeoniaSpacing.space8) {
            brandMark(height: Self.markHeight)
            placeAndStreak(place)
            // One pill of glass for both buttons, as a navigation bar groups the items beside each other.
            HStack(spacing: 0) {
                // Calls the partner, on the side of the row nearest their avatar.
                CallButton()
                JustUsButton(action: onOpenJustUs)
            }
            .environment(\.toolbarIconRoom, PaeoniaSpacing.space12)
            .padding(.horizontal, PaeoniaSpacing.space4)
            .glassEffect(.regular.interactive(), in: Capsule())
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

    /// `place`, a dot and the streak, over the map.
    func placeAndStreak(_ place: AnyView?) -> some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if let place {
                place
                if dailyChallengeStreak.isVisible {
                    Text(verbatim: "·")
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .accessibilityHidden(true)
                }
            }
            if dailyChallengeStreak.isVisible {
                DailyStreakToolbarLabel(state: dailyChallengeStreak, onTap: onTapStreak, isInline: true)
                    // A cut-off count says nothing, so the distance gives way first.
                    .fixedSize()
                    // Fades in once the streak is known instead of popping in.
                    .transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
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

        // Beside the map, the streak sits over the open map, by the distance.
        if dailyChallengeStreak.isVisible && !usesMapHeader {
            ToolbarItem(placement: .principal) {
                DailyStreakToolbarLabel(state: dailyChallengeStreak, onTap: onTapStreak, isInline: true)
            }
            // Flat in the middle, as on the iPhone's header.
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
        // All the room from `x` to the trailing side, not exactly the width just measured, which rounds
        // to the pixel and can leave a line of several texts a hair short, so one of them truncates.
        title.place(
            at: CGPoint(x: x, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: end - x, height: bounds.height)
        )
    }
}
