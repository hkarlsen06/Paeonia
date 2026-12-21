import SwiftUI

extension EnvironmentValues {
    /// The count and the small call would occupy the same place between the players.
    @Entry var boardCountInResult = false
}

/// The board and player slots in one layout pass. A column that scrolls suppresses
/// these regions, so scrolling never pulls the picture along with the players.
enum BoardGameFrames: PreferenceKey {
    enum Part { case me, partner, portrait, board }

    static var defaultValue: [Part: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Part: Anchor<CGRect>], nextValue: () -> [Part: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

extension View {
    func boardGameFrame(_ part: BoardGameFrames.Part) -> some View {
        transformAnchorPreference(key: BoardGameFrames.self, value: .bounds) { frames, anchor in
            frames[part] = anchor
        }
    }

    /// The board and its rows lay themselves out without consulting the size of the
    /// floating picture. Pinching a video never resizes the board or moves Ludo's camera.
    func boardPartnerLayout() -> some View {
        overlayPreferenceValue(BoardGameFrames.self) { frames in
            GeometryReader { proxy in
                if let portrait = frames[.portrait] {
                    let face = proxy[portrait]
                    Color.clear
                        .frame(width: face.width, height: face.height)
                        .partnerOverlayRegion(.playerPortrait)
                        .position(x: face.midX, y: face.midY)
                }
                if let mine = frames[.me], let theirs = frames[.partner] {
                    let left = proxy[mine]
                    let right = proxy[theirs]
                    let top = min(left.minY, right.minY)
                    // A wide layout has the board beside the players.
                    let bottom = frames[.board].map { proxy[$0].minY - PaeoniaSpacing.space4 }
                        ?? max(left.maxY, right.maxY)
                    let width = right.minX - left.maxX - 2 * PaeoniaSpacing.space8
                    if width > 0, bottom > top {
                        Color.clear
                            .frame(width: width, height: bottom - top)
                            .partnerOverlayRegion(.boardVideo)
                            .position(x: (left.maxX + right.minX) / 2, y: (top + bottom) / 2)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

extension CallOverlayModel {
    var playerOpensCard: Bool {
        isOnPlayerPortrait && !presence.mode.isExpanded && presence.status?.callout == nil
    }

    var onlyPlayerPortrait: Bool {
        guard playerOpensCard, portraitDrag == nil, let status = presence.status else { return false }
        return status.pill == nil && !status.hasJustMet
    }

    /// While the portrait owns the button, only the place pill beside it takes touches
    /// in the overlay window. An open card or notice takes the entire row again.
    var activeAvatarFrame: CGRect {
        if onlyPlayerPortrait { return .zero }
        guard playerOpensCard, let avatarSpot else { return avatarFrame }
        return avatarFrame.divided(
            atDistance: PresenceAvatar.outerSize.width, from: avatarSpot.isLeading ? .minXEdge : .maxXEdge
        ).remainder
    }

    func dropPortrait(_ value: DragGesture.Value, motion: Animation?) {
        guard let avatarSpot else { return }
        let placement = placement(in: avatarLayerFrame)
        let landing = placement.landing(
            from: avatarSpot, translation: value.translation, velocity: value.velocity,
            bubble: PresenceAvatar.outerSize)
        withAnimation(motion) {
            portraitDrag = nil
            bubble.choose(landing.spot, in: placement.layout)
            if case let .tucked(spot) = landing { presence.tuck(spot.edge) }
        }
    }
}

/// The existing player row already speaks the turn, the outcome and the mark. Make that
/// same element the button while the partner is here, instead of stacking two targets.
struct BoardPartnerControl: ViewModifier {
    let isPartner: Bool
    let playerValue: String

    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        if isPartner, let overlay, overlay.playerOpensCard {
            let presence = overlay.presence
            content
                .contentShape(.rect)
                .onTapGesture { presence.expandStatusCard() }
                .gesture(drag(overlay))
                .accessibilityValue(spokenValue(presence))
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text(.presenceAvatarAccessibilityHint))
                .accessibilityIdentifier("presence.avatar")
                .accessibilityAction { presence.expandStatusCard() }
                .accessibilityAction(named: Text(.presenceActionTuck)) {
                    presence.tuck(overlay.avatarSpot?.edge ?? .trailing)
                }
                .accessibilityActions {
                    let name = overlay.participants.partnerName
                    if let destination = presence.status?.joinablePlace {
                        Button(.presenceActionGoToPartner(name)) { presence.open(.place(destination)) }
                    }
                    Button(.homePartnerStatusTitle(name)) { presence.open(.partnerStatus) }
                }
                .onChange(of: dragging) { _, active in
                    if !active { overlay.portraitDrag = nil }
                }
                .onDisappear { overlay.portraitDrag = nil }
        } else {
            content.accessibilityValue(Text(verbatim: playerValue))
        }
    }

    private func spokenValue(_ presence: PartnerPresenceModel) -> Text {
        let busy = status?.reading?.partnerTalkStatus
        let badges = PresenceAvailability.spokenValue(
            busy: busy?.isBusy(at: .now) == true ? busy : nil, unreadChats: presence.unreadChats.count)
        let activity = presence.status?.joinablePlace.map { String(localized: $0.status) } ?? ""
        return Text(verbatim: [playerValue, activity, badges].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func drag(_ overlay: CallOverlayModel) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($dragging) { _, dragging, _ in dragging = true }
            .onChanged { overlay.portraitDrag = $0.translation }
            .onEnded { overlay.dropPortrait($0, motion: reduceMotion ? nil : PaeoniaMotion.callOverlay) }
    }
}
