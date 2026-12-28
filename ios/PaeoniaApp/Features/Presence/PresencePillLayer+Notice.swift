import SwiftUI

extension PresencePillLayer {
    func didShow(_ notice: PresenceNotice) {
        // The title may have slid since it was measured, such as Us's distance as the streak comes in beside it.
        overlay.surroundings.measureMarks()
        // The window's layer stays the same, so VoiceOver hears of a new notice only from here.
        ScreenAnnouncement(notice.callout.accessibilityLabel(partnerName: partnerName)).post()
    }

    /// As wide as anything beside the face can get.
    func islandWidth(in layout: AvatarLayout) -> CGFloat {
        let area = layout.placement.area
        return area.width / 2 + abs(layout.position.center.x - area.midX) + PresenceAvatar.outerSize.width / 2
    }

    /// How far from the face the visible end of the glass is, when the words beside it take no room.
    private func faceEnd(in layout: AvatarLayout) -> CGFloat {
        PresenceAvatar.outerSize.width / 2 - PresenceAvatar.glassInset(scale: layout.position.scale)
    }

    /// A notice in a toolbar lies over all of the buttons that belong together beside the avatar, or none of them.
    /// It stops before the title, the buttons on the other side and an iPad's tabs.
    private func noticeWidth(in layout: AvatarLayout) -> PresenceNoticeWidth {
        let full = islandWidth(in: layout) - PresenceAvatar.outerSize.width
        guard layout.placement.toolbarAvatar != nil else { return PresenceNoticeWidth(full: full) }
        let row = topRow(in: layout)
        let isLeading = layout.position.edge == .leading
        let face = face(in: layout).x
        // How far past the face each of them starts and ends.
        func span(_ rect: CGRect) -> ClosedRange<CGFloat> {
            let near = isLeading ? rect.minX - face : face - rect.maxX
            let start = near - faceEnd(in: layout)
            return start ... start + rect.width
        }
        let middle = span(row.tabs ?? row.title ?? overlay.avatarLayerFrame).middle
        let buttons = row.buttons.map(span).filter { $0.lowerBound > 0 }
        let across = buttons.filter { $0.middle > middle } + [row.tabs].compactMap { $0.map(span) }
        let gap = PaeoniaSpacing.space12
        func stop(_ span: ClosedRange<CGFloat>) -> ClosedRange<CGFloat> {
            max(0, span.lowerBound - gap) ... span.upperBound
        }
        return PresenceNoticeWidth(
            full: min(full, max(0, (across.map(\.lowerBound).min() ?? .infinity) - gap)),
            title: row.title.map(span).flatMap { $0.upperBound > 0 ? stop($0) : nil },
            buttons: buttons.filter { $0.middle <= middle }.map(stop))
    }

    func noticeFrame(in layout: AvatarLayout) -> PresenceNoticeFrame {
        PresenceNoticeFrame(width: noticeWidth(in: layout)) { noticeEnd = $0 }
    }

    /// The middle of the face, in the window.
    private func face(in layout: AvatarLayout) -> CGPoint {
        CGPoint(
            x: overlay.avatarLayerFrame.minX + layout.position.center.x,
            y: overlay.avatarLayerFrame.minY + layout.position.center.y)
    }

    private func topRow(in layout: AvatarLayout) -> PartnerTopRow {
        overlay.surroundings.topRow(at: face(in: layout))
    }

    /// Where the open card lies across a toolbar, from side to side. Nil while it opens anywhere else.
    func toolbarCard(in layout: AvatarLayout) -> ClosedRange<CGFloat>? {
        guard model.mode.isExpanded, layout.placement.toolbarAvatar != nil else { return nil }
        return toolbarSpan(
            width: cardWidth(in: layout) - 2 * PresenceAvatar.glassInset(scale: layout.position.scale), in: layout)
    }

    /// The width of the open card, with the room a toolbar's smaller glass leaves around it.
    func cardWidth(in layout: AvatarLayout) -> CGFloat {
        min(islandWidth(in: layout), PresenceStatusPanel.width)
    }

    /// What a notice covers now. Nil while there is none in a toolbar.
    func noticeCover(_ status: PresencePillStatus?, in layout: AvatarLayout) -> PresenceNoticeCover? {
        guard let status, let noticeEnd, layout.placement.toolbarAvatar != nil,
              islandContent(status, in: layout.placement).isNotice else { return nil }
        let span = toolbarSpan(width: 2 * faceEnd(in: layout) + noticeEnd, in: layout)
        return PresenceNoticeCover(span: span, row: topRow(in: layout))
    }

    /// What the notice covers fades out, so none of it shows through the glass or sticks out beside it.
    func fadeTopRow(under cover: PresenceNoticeCover?) {
        overlay.surroundings.notice = cover?.span
        overlay.surroundings.barFade.cover(cover?.span, in: cover?.row ?? PartnerTopRow())
        if cover == nil { noticeEnd = nil }
    }

    /// From the outer side of the face, in the window.
    private func toolbarSpan(width: CGFloat, in layout: AvatarLayout) -> ClosedRange<CGFloat> {
        let face = face(in: layout).x
        let end = faceEnd(in: layout)
        return layout.position.edge == .leading ? face - end ... face - end + width : face + end - width ... face + end
    }
}

/// Where a notice lies across a toolbar, and what stands there.
struct PresenceNoticeCover: Equatable {
    let span: ClosedRange<CGFloat>
    let row: PartnerTopRow
}

/// Gives a notice its width, and says what it came to.
struct PresenceNoticeFrame: ViewModifier {
    let width: PresenceNoticeWidth
    let onChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        width.callAsFunction { content }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onChange($0) }
    }
}

private extension ClosedRange<CGFloat> {
    var middle: CGFloat { (lowerBound + upperBound) / 2 }
}

extension PartnerPresenceModel {
    /// The words beside a face in a toolbar are a notice that leads nowhere, or "Here with you" in a game.
    var capsuleOpensNothing: Bool {
        guard let status else { return false }
        return status.callout.map { $0.destination == nil } ?? (status.hasJustMet && viewer.gameChat != nil)
    }
}

/// Lays a notice out beside the avatar as wide as its words, up to `full`. It stops before the screen's title,
/// unless too few of its words would show. Then it covers the whole title. It never ends in the middle of the
/// buttons beside the avatar, so no half of one sticks out.
struct PresenceNoticeWidth: Layout {
    /// Room for a few words.
    private static let readable: CGFloat = 160

    let full: CGFloat
    /// From the face to where the notice stops before the title, and to where the title ends.
    var title: ClosedRange<CGFloat>?
    /// The same for the buttons that belong together.
    var buttons: [ClosedRange<CGFloat>] = []

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let notice = subviews.first else { return .zero }
        let words = notice.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width
        let width = min(fitted(words), full)
        return CGSize(
            width: width, height: notice.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func fitted(_ words: CGFloat) -> CGFloat {
        var width = words
        if let title, words > title.lowerBound {
            width = title.lowerBound >= Self.readable ? title.lowerBound : max(words, title.upperBound)
        }
        return buttons.first { $0.contains(width) }?.upperBound ?? width
    }
}
