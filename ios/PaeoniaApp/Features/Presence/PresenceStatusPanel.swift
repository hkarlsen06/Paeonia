import SwiftUI

/// The readings open above or below the avatar, on the side with more room.
struct PresenceStatusPanel: View {
    static let width: CGFloat = 300

    let partnerName: String
    let status: PartnerStatusModel
    let presence: PresencePillStatus
    let downward: Bool
    let room: CGFloat
    /// A sheet with unsaved work may stay open under the card. Hide actions that would close it.
    let open: ((PresenceDestination) -> Void)?

    @AccessibilityFocusState(for: .voiceOver) private var headingFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        TimelineView(.everyMinute) { context in
            let summary = PartnerStatusSummary(status.reading, now: context.date)
            PanelHeight(limit: room) {
                ViewThatFits(in: .vertical) {
                    readings(summary, now: context.date)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        readings(summary, now: context.date)
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                }
                .padding(downward ? .bottom : .top, PaeoniaSpacing.space12)
                .padding(.horizontal, PaeoniaSpacing.space12)
            }
        }
        .task {
            // A tap on Us opens the card in a different window.
            headingFocused = true
            await status.askForFreshStatus()
        }
    }

    private func readings(_ summary: PartnerStatusSummary, now: Date) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if downward { Divider() }
            heading
            if let place = presence.joinablePlace, let open { join(place, open: open) }
            if summary.clock != nil || summary.hasBadge {
                Divider()
                PresenceStatusReadings(status: status, summary: summary, now: now)
            }
            if !downward { Divider() }
        }
        .foregroundStyle(.paeoniaTextPrimary)
    }

    private var heading: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            VStack(alignment: .leading, spacing: 0) {
                // An unsaved editor leaves the name in the action row beside the avatar.
                if open != nil { name }
                if presence.joinablePlace == nil || open == nil {
                    caption
                        .font(.footnote)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .monospacedDigit()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityFocused($headingFocused)
            Spacer(minLength: 0)
            if let open {
                Button { open(.partnerStatus) } label: {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.trailing, -PaeoniaSpacing.space8)
                .padding(.vertical, presence.joinablePlace == nil ? 0 : -PaeoniaSpacing.space8)
                .accessibilityLabel(Text(.homePartnerStatusTitle(partnerName)))
                .accessibilityIdentifier("presence.status.details")
            }
        }
    }

    /// The name, then "Away" smaller on the same baseline. A long name gives way first.
    private var name: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8))
        return layout {
            Text(verbatim: partnerName)
                .font(PaeoniaTypography.title)
                .lineLimit(presence.awaySince == nil || dynamicTypeSize.isAccessibilitySize ? nil : 1)
            if presence.awaySince != nil {
                Text(.presenceStatusAway)
                    .font(.callout)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize()
            }
        }
    }

    private var caption: Text {
        if let awaySince = presence.awaySince {
            // The name's line already says that they are away.
            return Text(
                .durationOffset(to: awaySince), format: open == nil ? PresenceAgeStyle.away : .reading)
        }
        if let place = presence.presence?.place {
            return Text(presence.joinablePlace == nil ? .presenceStatusWithYou : place.status)
        }
        return Text(verbatim: presence.headline(partnerName: partnerName))
    }

    private func join(_ place: AppPlace, open: @escaping (PresenceDestination) -> Void) -> some View {
        Button { open(.place(place)) } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                PresencePlaceIcon(place: place, side: 28)
                Text(place.status)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .accessibilityHidden(true)
            }
            .font(.callout.weight(.semibold))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(.paeoniaAccentWell, in: .rect(cornerRadius: PaeoniaRadius.radius12))
            .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityHint(Text(.presenceActionGoToPartner(partnerName)))
        .accessibilityIdentifier("presence.status.join")
    }
}

/// Uncover the readings from the face as the glass grows in both directions.
struct PresenceStatusReveal: Transition {
    let faceEdge: HorizontalEdge
    let downward: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        let radius = PresenceAvatar.outerSize.height / 2
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .mask {
                // The edge against the action row is straight. The opposite
                // corners follow the rounded end of the glass in either direction.
                UnevenRoundedRectangle(
                    topLeadingRadius: downward ? 0 : radius, bottomLeadingRadius: downward ? radius : 0,
                    bottomTrailingRadius: downward ? radius : 0, topTrailingRadius: downward ? 0 : radius,
                    style: .circular
                )
                .scaleEffect(
                    phase.isIdentity ? 1 : 0,
                    anchor: UnitPoint(x: faceEdge == .leading ? 0 : 1, y: downward ? 0 : 1))
            }
    }
}

/// Ask for the natural height first. A flexible frame would stretch the glass all the way to
/// the screen edge. With less room, the panel switches to its scroll view.
private struct PanelHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, max(0, limit)))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Presence and availability are distinct. A person can be busy while they are here or away.
struct PresenceAvailability: ViewModifier {
    let partner: PartnerPresence?
    let unreadChats: Int
    let showsActions: Bool
    /// The partner's name is right under the face, so nothing may hang down over it.
    var hasNameBelow = false
    /// The open card's line runs close under the face, so the mark ends level with the photo.
    var hasLineBelow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?

    func body(content: Content) -> some View {
        TimelineView(.everyMinute) { context in
            let busy = status?.reading?.partnerTalkStatus
            let isBusy = busy?.isBusy(at: context.date) == true
            let value = Self.spokenValue(busy: isBusy ? busy : nil, unreadChats: unreadChats)
            content
                .accessibilityValue(Text(verbatim: value))
                .overlay(alignment: .bottomTrailing) { indicator(isBusy: isBusy) }
                .overlay(alignment: .topTrailing) {
                    // Message carries the count while the buttons show.
                    if unreadChats > 0, !showsActions {
                        PresenceUnreadBadge(count: unreadChats)
                            .offset(x: PaeoniaSpacing.space4, y: -PaeoniaSpacing.space4)
                            .transition(reduceMotion ? .opacity : .paeoniaPop)
                    }
                }
        }
    }

    static func spokenValue(busy: TalkStatus?, unreadChats: Int) -> String {
        [
            busy.map { PartnerStatusText.busy(until: $0.busyUntil) },
            unreadChats > 0 ? String(localized: .presenceAvatarUnreadChats(unreadChats)) : nil,
        ].compactMap(\.self).formatted(.list(type: .and))
    }

    private func indicator(isBusy: Bool) -> some View {
        let symbol = isBusy ? nil : partner?.place?.activitySymbol
        let offset = symbol == nil ? 0 : PaeoniaSpacing.space4 + PaeoniaSpacing.space2
        return Group {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(.paeoniaTextInverse)
                    .frame(width: PaeoniaSpacing.space24, height: PaeoniaSpacing.space24)
                    .background(.paeoniaPresence, in: Circle())
            } else {
                let away = partner == nil
                Image(systemName: isBusy ? "minus.circle.fill" : away ? "circle" : "circle.fill")
                    .foregroundStyle(isBusy ? Color.paeoniaWarning : away ? .paeoniaTextSecondary : .paeoniaPresence)
            }
        }
        .font(.system(size: 12, weight: .bold))
        .padding(PaeoniaSpacing.space2)
        .background(.paeoniaBackgroundPrimary, in: Circle())
        .offset(x: offset, y: hasLineBelow ? -PaeoniaSpacing.space4 : hasNameBelow ? 0 : offset)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
