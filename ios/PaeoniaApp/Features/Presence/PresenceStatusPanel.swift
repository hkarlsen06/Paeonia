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
                    .scrollBounceBehavior(.basedOnSize)
                }
                .padding(downward ? .bottom : .top, PaeoniaSpacing.space16)
                .padding(.horizontal, PaeoniaSpacing.space16)
            }
        }
        .task {
            // A tap on Us opens the card in a different window.
            headingFocused = true
            await status.askForFreshStatus()
        }
    }

    private func readings(_ summary: PartnerStatusSummary, now: Date) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if downward { Divider() }
            heading(summary, now: now)
            if presence.isAway {
                Text(verbatim: presence.headline)
                    .font(PaeoniaTypography.caption.weight(.medium))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if summary.isBusy {
                Label {
                    Text(verbatim: PartnerStatusText.busy(until: summary.busyUntil))
                } icon: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.paeoniaWarning)
                        .accessibilityHidden(true)
                }
            }
            PartnerStatusReadings(
                status: status, partnerName: partnerName, summary: summary, now: now, currentOnly: true)
            if let place = presence.pill, let open { join(place, open: open) }
            if !downward { Divider() }
        }
        .foregroundStyle(.paeoniaTextPrimary)
    }

    private func heading(_ summary: PartnerStatusSummary, now: Date) -> some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if let clock = summary.clock {
                VStack(alignment: .leading, spacing: 0) {
                    Text(.homePartnerStatusLocalTime)
                        .font(PaeoniaTypography.caption.weight(.medium))
                        .foregroundStyle(.paeoniaTextSecondary)
                    Text(verbatim: clock.timeText(at: now))
                        .font(PaeoniaTypography.title)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityFocused($headingFocused)
                .accessibilityIdentifier("presence.status.clock")
            } else {
                Text(.homePartnerStatusTitle(partnerName))
                    .font(PaeoniaTypography.sectionTitle)
                    .accessibilityFocused($headingFocused)
            }
            Spacer(minLength: 0)
            if let open {
                Button { open(.partnerStatus) } label: {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .paeoniaTapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(.homePartnerStatusTitle(partnerName)))
                .accessibilityIdentifier("presence.status.details")
            }
        }
    }

    private func join(_ place: AppPlace, open: @escaping (PresenceDestination) -> Void) -> some View {
        Button { open(.place(place)) } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                PresencePlaceIcon(place: place, side: 28)
                Text(verbatim: place.pillTitle())
                    .font(PaeoniaTypography.bodyEmphasis)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.callout.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PaeoniaSpacing.space12)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(.paeoniaAccentWell, in: .rect(cornerRadius: PaeoniaRadius.radius12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(.presenceActionGoToPartner(partnerName)))
        .accessibilityIdentifier("presence.status.join")
    }
}

/// Uncover the readings from the face as the glass grows in both directions.
struct PresenceStatusReveal: Transition {
    let faceEdge: HorizontalEdge
    let downward: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .mask {
                Rectangle()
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
    let isAway: Bool
    let unreadChats: Int
    let showsActions: Bool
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
        Image(systemName: isBusy ? "minus.circle.fill" : isAway ? "circle" : "circle.fill")
            .accessibilityHidden(true)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(isBusy ? Color.paeoniaWarning : isAway ? .paeoniaTextSecondary : .paeoniaPresence)
            .padding(PaeoniaSpacing.space2)
            .background(.paeoniaBackgroundPrimary, in: Circle())
            .allowsHitTesting(false)
    }
}
