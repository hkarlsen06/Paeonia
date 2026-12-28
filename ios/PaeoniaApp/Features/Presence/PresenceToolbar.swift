import SwiftUI

/// Draw the cached face with the bar until the floating window takes over.
/// Only the live avatar has gestures, an accessibility element and activity.
struct PresenceToolbarSlot: View {
    /// The avatar stands in for the partner's own picture here, from whichever side it is on.
    var isPartnerPicture = false
    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.partnerOverlayTracksSlide) private var slides
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
            .overlay {
                if let overlay, overlay.shownLayer == .hidden {
                    PresenceAvatar(overlay: overlay, isAway: true)
                        .modifier(PresenceAvailability(partner: nil, unreadChats: 0, showsActions: false))
                        .environment(PartnerStatusModel?.none)
                        .scaleEffect(PaeoniaSpacing.compactButtonHeight / PresenceAvatar.outerSize.height)
                        .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                        // Behind the face, as in `PresenceIsland`. A navigation bar bleaches gray content inside glass.
                        .background { Color.clear.paeoniaGlassEffect(.regular, in: Circle()) }
                        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, y: 4)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(
                            reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.callOverlay)))
                }
            }
            .partnerOverlayRegion(isPartnerPicture ? .partnerPicture : slides ? .slidingToolbarAvatar : .toolbarAvatar)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Fades out while the partner's open card or a notice lies over this part of the toolbar, and back as it
    /// leaves. A notice ends beside these buttons and never in the middle of them, or keeps clear of a title.
    /// With `isInTopRow` false they stand under the row, where only the card reaches.
    func givesWayToPresenceCard(
        as region: PartnerOverlayRegion = .barButtons, isInTopRow: Bool = true
    ) -> some View {
        modifier(PresenceCardClearance(isInTopRow: isInTopRow)).partnerOverlayRegion(region)
    }
}

private struct PresenceCardClearance: ViewModifier {
    let isInTopRow: Bool

    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var span: ClosedRange<CGFloat>?

    func body(content: Content) -> some View {
        let isUnderCard = isUnder(overlay?.toolbarCard)
        let isUnderNotice = isInTopRow && isUnder(overlay?.surroundings.notice)
        let noticeFade = isUnderNotice
            ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange.delay(PartnerBarFade.delayBeforeReturn)
        content
            .opacity(isUnderCard ? 0 : 1)
            .animation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.callOverlay, value: isUnderCard)
            // VoiceOver finds nothing at zero, and a notice says nothing about what it covers.
            .opacity(isUnderNotice ? 0.02 : 1)
            .animation(noticeFade, value: isUnderNotice)
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let frame = proxy.frame(in: .global)
                return frame.minX ... frame.maxX
            } action: { span = $0 }
    }

    private func isUnder(_ cover: ClosedRange<CGFloat>?) -> Bool {
        cover.map { span?.overlaps($0) == true } ?? false
    }
}

extension CallOverlayModel: PartnerOverlayHost {
    var regions: any PartnerRegionTracking { surroundings }
    var toolbarAvatarPlace: AnyView { AnyView(PresenceToolbarSlot()) }

    /// Where the front tab's bar has the avatar now, in the window.
    var toolbarAvatarSlot: CGRect? {
        guard let edge = toolbarAvatarEdge else { return nil }
        return surroundings.toolbarPlace ?? surroundings.pushedBar?.slot(at: edge)
    }

    var toolbarAvatarEdge: HorizontalEdge? {
        // Measure the slot while the launch screen is still up. Waiting for the
        // overlay window to show would move the other buttons after the reveal.
        guard spot.height == .top else { return nil }
        if shownLayer != .presence {
            guard shownLayer == .hidden, callLayer == nil, presence.reservesAvatarSpace else { return nil }
        }
        // Under a cover the slot stays, so the buttons beside it don't move and the avatar can go back in.
        guard !presence.isPutAway else { return nil }
        // Leave a face dropped further along the top where the person put it.
        if let x = spot.x {
            let distance = spot.isLeading ? x : avatarLayerFrame.width - x
            guard distance <= CallBubblePlacement.margin + PresenceAvatar.outerSize.width else { return nil }
        }
        return spot.edge
    }
}
