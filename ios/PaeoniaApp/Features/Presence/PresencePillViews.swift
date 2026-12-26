import SwiftUI

/// The partner's avatar as one glass capsule, the way the Dynamic Island holds a notification. On its
/// own the capsule is as wide as the face, so it is a circle. A notice or the buttons stretch that
/// same glass toward the middle of the screen, and the face stays where it was at the `faceEdge` end.
/// Only the status card grows vertically, with the face in the row at the `faceRow` end.
/// The glass is the ring pill's background (`CallMorphPart.background`), so a call grows out of it.
struct PresenceIsland<Content: View, Face: View, Details: View, RowDrag: Gesture>: View {
    let faceEdge: HorizontalEdge
    /// `.bottom` when the glass grows up from the face's row, and `.top` when it grows down.
    let faceRow: VerticalAlignment
    let faceScale: CGFloat
    let showsContent: Bool
    /// The content is a whole sentence. The capsule grows as tall as it needs, on the open card's darker
    /// glass, so it reads over anything. Other content stays one row tall.
    var holdsSentence = false
    let expanded: Bool
    let rowDrag: RowDrag
    @ViewBuilder let content: Content
    @ViewBuilder let face: Face
    @ViewBuilder let details: Details

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var glassInset: CGFloat { PresenceAvatar.glassInset(scale: faceScale) }

    var body: some View {
        VStack(alignment: faceEdge == .leading ? .leading : .trailing, spacing: 0) {
            if faceRow == .bottom { details.padding([.top, .horizontal], glassInset) }
            // Keep the drag alive when its first movement closes the toolbar.
            row.gesture(rowDrag)
            if faceRow == .top { details.padding([.bottom, .horizontal], glassInset) }
        }
        .background {
            let tint = expanded || holdsSentence ? Color.paeoniaBackgroundSecondary.paeoniaShade(.medium) : nil
            Color.clear
                .paeoniaGlassEffect(.regular.tint(tint).interactive(), in: glass)
                .callMorph(.background)
                .padding(glassInset)
        }
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, y: 4)
    }

    private var row: some View {
        // Scaling the entire island gives new text a moving origin as the glass
        // grows. Only the face and its ring need to fit the toolbar.
        let portrait = face.scaleEffect(faceScale)
        return HStack(alignment: faceRow, spacing: 0) {
            if faceEdge == .leading { portrait }
            if showsContent {
                content
                    .frame(height: holdsSentence ? nil : PresenceAvatar.outerSize.height)
                    .frame(minHeight: PresenceAvatar.outerSize.height)
                    .transition(reduceMotion ? .opacity : contentTransition)
            }
            if faceEdge == .trailing { portrait }
        }
    }

    /// A capsule while it is one row tall. Taller, its corners stay round around the face and the button
    /// at the other end, also in a toolbar, where the glass is closer to them.
    private var glass: RoundedRectangle {
        RoundedRectangle(cornerRadius: PresenceAvatar.outerSize.height / 2 - glassInset, style: .circular)
    }

    private var contentTransition: AnyTransition {
        AnyTransition(IslandReveal(faceEdge: faceEdge))
    }
}

/// Uncovers the content from the face's side at the pace the glass stretches over it, so no text
/// or button shows outside the glass on the way.
private struct IslandReveal: Transition {
    let faceEdge: HorizontalEdge

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .mask {
                IslandRevealShape(
                    progress: phase.isIdentity ? 1 : 0, faceEdge: faceEdge,
                    height: PresenceAvatar.outerSize.height)
            }
    }
}

/// The part of the content the glass covers `progress` of the way, with the glass's round end on
/// the side away from the face. Fully open it reaches past the content, so a badge that pokes out
/// of a button stays whole.
nonisolated private struct IslandRevealShape: Shape {
    var progress: CGFloat
    let faceEdge: HorizontalEdge
    /// The glass's height while it is one row tall, which also sets how round its end is.
    let height: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress < 1 else { return Path(rect.insetBy(dx: 0, dy: -rect.height)) }
        let width = rect.width * max(progress, 0)
        let shownHeight = max(rect.height, height)
        let shown = CGRect(
            x: faceEdge == .leading ? rect.minX : rect.maxX - width, y: rect.midY - shownHeight / 2,
            width: width, height: shownHeight)
        let radius = min(height, width) / 2
        let end = faceEdge == .leading
            ? UnevenRoundedRectangle(bottomTrailingRadius: radius, topTrailingRadius: radius)
            : UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius)
        return end.path(in: shown)
    }
}

/// The partner's face, gray while they are out of the app. Its photo is the one the ring pill and
/// the call screen grow out of (`CallMorphPart`). The glass around it is `PresenceIsland`'s.
struct PresenceAvatar: View {
    let overlay: CallOverlayModel
    let isAway: Bool

    static let size: CGFloat = 44
    /// The face with the glass around it, which is what sits at the edge.
    static let outerSize = CGSize(width: size + 2 * PaeoniaSpacing.space4, height: size + 2 * PaeoniaSpacing.space4)

    /// How far the glass is inside the layout's edges, where a toolbar draws it at `scale`.
    static func glassInset(scale: CGFloat) -> CGFloat { outerSize.height * (1 - scale) / 2 }

    var body: some View {
        PaeoniaProfilePhotoAvatar(
            mediaAssetID: overlay.participants.partnerProfilePhotoAssetID,
            name: overlay.participants.partnerName,
            tint: .paeoniaPartner,
            size: Self.size,
            handoff: overlay.avatarPhoto
        )
        .grayscale(isAway ? 1 : 0)
        // Match the dimming across the app's glass and the transparent overlay window.
        .brightness(isAway ? -0.08 : 0)
        .padding(PaeoniaSpacing.space4)
        // The photo's own frame, which the call's photo matches.
        .frame(width: Self.size, height: Self.size)
        .callMorph(.photo, size: Self.size)
        .padding(PaeoniaSpacing.space4)
    }
}

/// The count of the chats with something from the partner this person has not read, at the
/// avatar's top corner, or on Message while the buttons show. It stays after the notice about it
/// has gone.
struct PresenceUnreadBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: count > 9 ? "9+" : count.formatted())
            .font(PaeoniaTypography.caption.weight(.bold))
            // The button speaks the full count. Keep the visual mark clear of its glyph.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .paeoniaRollingNumber(Double(min(10, count)))
            .foregroundStyle(.paeoniaTextInverse)
            .padding(.horizontal, PaeoniaSpacing.space4)
            .frame(minWidth: 20, minHeight: 20)
            .background(.paeoniaAccentPrimary, in: Capsule())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Beside the avatar a notice stays one row tall. On a call it has room for more lines.
/// VoiceOver always reads the full notice.
struct PresenceCalloutContent: View {
    /// Keeps a notice to a readable width on an iPad. A phone has less room than this beside the face.
    static let textWidthCap: CGFloat = 360

    let callout: PresenceCallout
    let partnerName: String
    let canOpen: Bool
    var besideAvatar = false
    let open: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: open) {
            HStack(spacing: PaeoniaSpacing.space8) {
                icon
                // As wide as the words, up to the room beside the face or the cap. A frame with a
                // largest width would always take all of it and stretch the capsule.
                WidthCap(PresenceCalloutContent.textWidthCap) {
                    if callout == .partnerSeesYou {
                        sentence
                    } else if besideAvatar {
                        ViewThatFits(in: .vertical) {
                            preview
                            Text(verbatim: callout.detail(partnerName: partnerName) ?? title)
                                .font(PaeoniaTypography.body)
                                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                                .foregroundStyle(.paeoniaTextPrimary)
                        }
                        .lineLimit(1)
                    } else {
                        preview
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space4)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(!canOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: callout.accessibilityLabel(partnerName: partnerName)))
        .accessibilityHint(canOpen ? Text(hint) : Text(verbatim: ""))
        .accessibilityAddTraits(canOpen ? .isButton : [])
        .accessibilityIdentifier("presence.notice")
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(verbatim: title)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
            if let detail = callout.detail(partnerName: partnerName) {
                Text(verbatim: detail)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
            }
        }
        .multilineTextAlignment(.leading)
    }

    /// A long name or large text gives the whole sentence more lines, and the capsule grows with it
    /// (`PresenceIsland.holdsSentence`).
    private var sentence: some View {
        Text(verbatim: title)
            .font(PaeoniaTypography.caption.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, PaeoniaSpacing.space4)
    }

    private var title: String {
        callout.title(partnerName: partnerName)
    }

    private var hint: LocalizedStringResource {
        if case .place(.chat) = callout.destination { return .presenceNoticeOpenChatAccessibilityHint }
        return .presenceNoticeOpenAccessibilityHint
    }

    @ViewBuilder
    private var icon: some View {
        switch callout {
        case let .game(kind, _):
            PaeoniaBannerGameIcon(kind: kind)
                .frame(width: 28, height: 28)
        case .typing:
            PaeoniaTypingDots()
        case .message, .leftApp, .partnerSeesYou:
            EmptyView()
        case let .update(update):
            if let link = update.deepLink {
                PaeoniaDeepLinkIcon(link: link)
                    .frame(width: 28, height: 28)
            }
        case let .together(notice):
            PaeoniaDeepLinkIcon(link: notice.link)
                .frame(width: 28, height: 28)
        case .startedSharingLocation:
            Image(systemName: "location.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }
}

/// Call and Message stay beside the face, within reach from either end of the card.
struct PresenceActions: View {
    let partnerName: String
    /// The chat Message opens (`PartnerPresenceModel.messageTarget`). Nil hides Message.
    let messageChat: ThreadChatSubject?
    let unreadChats: Int
    let call: () -> Void
    let message: (ThreadChatSubject) -> Void

    var body: some View {
        ViewThatFits {
            buttons(showTitles: true)
            buttons(showTitles: false)
        }
        .padding(.horizontal, PaeoniaSpacing.space8)
    }

    private func buttons(showTitles: Bool) -> some View {
        PresenceActionRow {
            PresenceActionButton(
                title: showTitles ? .presenceToolbarCallTitle : nil, symbol: "phone.fill",
                label: .callsCallPartner(partnerName), identifier: "presence.call", action: call)
            if let messageChat {
                PresenceActionButton(
                    title: showTitles ? .presenceToolbarMessageTitle : nil, symbol: "bubble.left.fill",
                    label: messageLabel(messageChat), identifier: "presence.message", badgeCount: unreadChats,
                    action: { message(messageChat) }
                )
                .accessibilityValue(
                    unreadChats > 0 ? Text(.presenceAvatarUnreadChats(unreadChats)) : Text(verbatim: ""))
            }
        }
    }

    private func messageLabel(_ chat: ThreadChatSubject) -> LocalizedStringResource {
        switch chat {
        case let .game(game):
            .presenceToolbarMessageGameAccessibilityLabel(partnerName, String(localized: game.kind.name))
        case .question: .presenceToolbarMessageQuestionAccessibilityLabel(partnerName)
        case .memory: .presenceToolbarMessageMemoryAccessibilityLabel(partnerName)
        case .story: .presenceToolbarMessageStoryAccessibilityLabel(partnerName)
        case .couple: .presenceToolbarMessageAccessibilityLabel(partnerName)
        }
    }
}

/// Shares the width out evenly. The titles only fit when the longest one does in its share.
nonisolated private struct PresenceActionRow: Layout {
    private static let spacing = PaeoniaSpacing.space8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let count = CGFloat(sizes.count)
        let ideal = CGSize(
            width: (sizes.map(\.width).max() ?? 0) * count + Self.spacing * max(count - 1, 0),
            height: sizes.map(\.height).max() ?? 0
        )
        return CGSize(width: proposal.replacingUnspecifiedDimensions(by: ideal).width, height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let count = CGFloat(subviews.count)
        let width = (bounds.width - Self.spacing * (count - 1)) / count
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (width + Self.spacing)
            subview.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

private struct PresenceActionButton: View {
    let title: LocalizedStringResource?
    let symbol: String
    let label: LocalizedStringResource
    let identifier: String
    var badgeCount = 0
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityHidden(true)
                if let title {
                    Text(title).font(.subheadline.weight(.semibold))
                }
            }
            .fixedSize()
            .padding(.horizontal, PaeoniaSpacing.space8)
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(minWidth: PaeoniaSpacing.compactButtonHeight, maxWidth: .infinity)
            // Equal insets keep the capsule concentric with the glass around the avatar.
            .frame(height: PresenceAvatar.outerSize.height - 2 * PaeoniaSpacing.space8)
            .background(Color.paeoniaTextPrimary.paeoniaShade(.subtle), in: Capsule())
            .overlay(alignment: .topTrailing) {
                if badgeCount > 0 {
                    PresenceUnreadBadge(count: badgeCount)
                        .offset(x: PaeoniaSpacing.space4, y: -PaeoniaSpacing.space4)
                        .transition(reduceMotion ? .opacity : .paeoniaPop)
                }
            }
            .frame(height: PresenceAvatar.outerSize.height)
            .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }
}

/// What sticks out at the edge while the avatar is tucked away: a chevron that points back in, and a
/// dot while a notice waits for it to come back.
struct PresenceTab: View {
    let edge: HorizontalEdge
    /// What VoiceOver calls the tab, the partner's avatar's by default.
    let label: Text
    var identifier = "presence.tab"
    let hasWaitingNotice: Bool
    /// A symbol under the chevron for something that goes on while the window is tucked away, such
    /// as this phone sharing its screen during a call.
    var mark: String?

    init(edge: HorizontalEdge, partnerName: String, hasWaitingNotice: Bool) {
        self.init(
            edge: edge, label: Text(.presenceTabAccessibilityLabel(partnerName)), hasWaitingNotice: hasWaitingNotice)
    }

    /// A tab for something else tucked at the edge, such as the call's window of the partner's screen.
    init(
        edge: HorizontalEdge, label: Text, identifier: String = "presence.tab", hasWaitingNotice: Bool,
        mark: String? = nil
    ) {
        self.edge = edge
        self.label = label
        self.identifier = identifier
        self.hasWaitingNotice = hasWaitingNotice
        self.mark = mark
    }

    nonisolated static let size = CGSize(width: 24, height: 56)

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            Image(systemName: edge == .trailing ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: mark == nil ? 20 : 16, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            if let mark {
                Image(systemName: mark)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.paeoniaRecording)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .paeoniaGlassEffect(.regular.interactive(), in: shape)
        .overlay(alignment: edge == .trailing ? .topLeading : .topTrailing) {
            if hasWaitingNotice {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 10, height: 10)
                    .offset(x: edge == .trailing ? -3 : 3, y: -3)
            }
        }
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 8, y: 3)
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(hasWaitingNotice ? Text(.presenceTabNewNotice) : Text(verbatim: ""))
        .accessibilityIdentifier(identifier)
    }

    /// Rounded on the side that faces the screen, flat against the edge.
    private var shape: UnevenRoundedRectangle {
        let radius = PaeoniaRadius.radius12
        return edge == .trailing
            ? UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius)
            : UnevenRoundedRectangle(bottomTrailingRadius: radius, topTrailingRadius: radius)
    }
}

/// Lays its content out no wider than `width`, and as narrow as the content wants below it.
struct WidthCap: Layout {
    let width: CGFloat

    init(_ width: CGFloat) {
        self.width = width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let capped = ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
        return subviews.first?.sizeThatFits(capped) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
