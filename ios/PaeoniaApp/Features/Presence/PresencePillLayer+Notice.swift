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

    /// A notice in a toolbar lies over the buttons beside the avatar and stops before the screen's title.
    func noticeWidth(in layout: AvatarLayout) -> PresenceNoticeWidth {
        let full = islandWidth(in: layout) - PresenceAvatar.outerSize.width
        guard layout.placement.toolbarAvatar != nil, let title = title(in: layout) else {
            return PresenceNoticeWidth(full: full)
        }
        let face = layout.position.center.x
        let faceEnd = PresenceAvatar.outerSize.width / 2
        let near = layout.position.edge == .leading ? title.minX - face : face - title.maxX
        let start = max(0, near - faceEnd - PaeoniaSpacing.space8)
        let end = near + title.width - faceEnd + PaeoniaSpacing.space8
        return PresenceNoticeWidth(full: full, title: end > start ? start ... end : nil)
    }

    private func title(in layout: AvatarLayout) -> CGRect? {
        layout.placement.layout.title
            ?? overlay.surroundings.title?.offsetBy(dx: -overlay.avatarLayerFrame.minX, dy: 0)
    }
}

extension PartnerPresenceModel {
    /// The words beside a face in a toolbar are a notice that leads nowhere, or "Here with you" in a game.
    var capsuleOpensNothing: Bool {
        guard let status else { return false }
        return status.callout.map { $0.destination == nil } ?? (status.hasJustMet && viewer.gameChat != nil)
    }
}

/// Lays a notice out beside the avatar as wide as its words, up to `full`. It stops before the screen's title,
/// unless too few of its words would show. Then it covers the whole title, so no half of it sticks out.
struct PresenceNoticeWidth: Layout {
    /// Room for a few words.
    private static let readable: CGFloat = 160

    let full: CGFloat
    /// From the face to where the title starts and where it ends.
    var title: ClosedRange<CGFloat>?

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
        guard let title, words > title.lowerBound else { return words }
        return title.lowerBound >= Self.readable ? title.lowerBound : max(words, title.upperBound)
    }
}
