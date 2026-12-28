import SwiftUI

/// The buttons in the top corners of the camera and its editor. The partner's avatar takes the top
/// right corner, and the column of buttons there starts one slot further down. Without the avatar
/// the buttons go up to the corner. Moved to the left side, it stands beside the button there.
struct StoryTopRow<Leading: View, Trailing: View>: View {
    /// The right side has only Done, which stands beside the avatar instead of under it.
    var isTrailingBeside = false
    /// The person is drawing, moving something or recording, so no button moves until they are done.
    let isHeld: Bool
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    /// The avatar's side as shown. Outside nil before the row is up, inside nil without an avatar.
    @State private var shownEdge: HorizontalEdge??
    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private struct Change: Equatable {
        let edge: HorizontalEdge?
        let isHeld: Bool
    }

    var body: some View {
        let current = overlay?.cameraAvatarEdge
        let edge = shownEdge ?? current
        let isBeside = isTrailingBeside || verticalSizeClass == .compact
        let corner = isBeside
            ? AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space8))
            : AnyLayout(VStackLayout(alignment: .trailing, spacing: Self.columnSpacing))
        HStack(alignment: .top, spacing: PaeoniaSpacing.space8) {
            leading
                .partnerOverlayRegion(.cornerButtons)
                .givesWayToPresenceCard()
            if edge == .leading { PresenceToolbarSlot() }
            Spacer(minLength: 0)
            corner {
                if edge == .trailing, !isBeside { PresenceToolbarSlot() }
                trailing
                    .partnerOverlayRegion(isTrailingBeside ? .finishButton : .cornerButtons)
                    .givesWayToPresenceCard(isInTopRow: isBeside || edge != .trailing)
                if edge == .trailing, isBeside { PresenceToolbarSlot() }
            }
        }
        // An iPad window's own buttons sit in this corner.
        .containerCornerOffset(.leading, sizeToFit: true)
        .padding([.horizontal, .top], PaeoniaSpacing.space12)
        .onChange(of: Change(edge: current, isHeld: isHeld), initial: true) { _, change in
            guard shownEdge != nil else { return shownEdge = .some(change.edge) }
            guard !change.isHeld else { return }
            // As the avatar itself moves.
            withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.callOverlay) {
                shownEdge = .some(change.edge)
            }
        }
    }

    /// Between the buttons of the column, and between them and the avatar.
    static var columnSpacing: CGFloat { PaeoniaSpacing.space12 }
}

/// As much room as one button, for a corner without buttons where the avatar would move without it.
struct StoryTopRowGap: View {
    var body: some View {
        Color.clear
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private extension CallOverlayModel {
    /// The avatar's side of the row, or nil without it there. Over a chat, the camera is a cover, and
    /// an avatar the person moved there floats where they put it.
    var cameraAvatarEdge: HorizontalEdge? {
        if let cover = surroundings.cover, bubble.adjustments[.screen(cover.id)]?.spot != nil { return nil }
        return toolbarAvatarEdge
    }
}
