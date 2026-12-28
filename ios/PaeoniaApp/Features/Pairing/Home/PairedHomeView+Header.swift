import SwiftUI

/// The streak, distance and actions in the Us header.
extension PairedHomeView {
    /// The streak and the buttons in one row, with both partners and their stories under it.
    var homeHeader: some View {
        // The avatars and their note bubbles sit below the bar, where the map layout puts
        // its row of avatars, so they keep their place when one layout fades into the other.
        VStack(spacing: PaeoniaSpacing.space8) {
            if drawsOwnHeader {
                actionsRow()
            }
            if let stories, let storyPeople {
                HomeStoriesStrip(
                    viewModel: stories, people: storyPeople,
                    matchesMapRow: drawsOwnHeader,
                    partnerLocationCapturedAt: locationMapState.partnerCapturedAt
                )
            }
        }
    }

    /// Center the distance in the space between the streak and the buttons.
    func actionsRow(place: AnyView? = nil) -> some View {
        let avatarEdge = callOverlay?.toolbarAvatarEdge
        return HStack(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space8) {
                if avatarEdge == .leading { PresenceToolbarSlot() }
                if dailyChallengeStreak.isVisible {
                    streak
                        .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 1)
                        .givesWayToPresenceCard()
                        .transition(.opacity)
                }
            }
            if let place {
                place
                    .partnerOverlayRegion(.title)
                    .frame(maxWidth: .infinity)
                    .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 1)
                    .givesWayToPresenceCard()
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: PaeoniaSpacing.space8) {
                // Keep the avatar outside the glass shared by Call and Just us.
                HStack(spacing: 0) {
                    CallButton()
                    JustUsButton(action: onOpenJustUs)
                }
                .environment(\.toolbarIconRoom, PaeoniaSpacing.space12)
                .padding(.horizontal, PaeoniaSpacing.space4)
                .paeoniaGlassEffect(.regular.interactive(), in: Capsule())
                .givesWayToPresenceCard()
                if avatarEdge == .trailing { PresenceToolbarSlot() }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: PaeoniaSpacing.compactButtonHeight)
        // The system margin is where the other tabs' navigation bars put their items.
        .contentMargins(for: .container, edges: .horizontal)
        // In an iPad window the close and resize controls sit in the top leading corner,
        // where the streak would be. The row starts after them, as a navigation bar's items do.
        .containerCornerOffset(.leading, sizeToFit: true)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: dailyChallengeStreak.isVisible)
    }

    private var streak: some View {
        DailyStreakToolbarLabel(state: dailyChallengeStreak, onTap: onTapStreak, isInline: true)
            .fixedSize()
    }

    @ToolbarContentBuilder
    var barItems: some ToolbarContent {
        if dailyChallengeStreak.isVisible {
            ToolbarItem(placement: .topBarLeading) { streak }
                .sharedBackgroundVisibility(.hidden)
        }

        ToolbarItem(placement: .topBarTrailing) {
            CallButton()
        }

        ToolbarItem(placement: .topBarTrailing) {
            JustUsButton(action: onOpenJustUs)
        }
        // The last to go into the bar's "..." menu, in a window too narrow for all of them.
        .visibilityPriority(.high)
        if barRoom == .buttonsAndAvatar { PresenceToolbarItem() }
    }
}
