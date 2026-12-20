// Derived from exyte/Chat's UIList (MIT licence, Copyright (c) 2019 exyte).

import SwiftUI
import UIKit

/// The chat's rows in a table drawn upside down, so it opens on the newest row at the bottom and
/// older pages grow above it without moving what is on screen.
struct ThreadChatList<Row: View>: UIViewRepresentable {
    let sections: [ThreadChatListSection]
    let scrollRequest: ThreadChatScrollRequest?
    let olderMessages: ThreadChatOlderMessages
    /// The composer's height plus clearance. The composer overlays the list, so this is the flipped table's top inset.
    let bottomInset: CGFloat
    let canOpenMenu: (String) -> Bool
    let onOpenMenu: (ThreadChatMenuSource) -> Void
    let onOffsetChange: (CGFloat) -> Void
    let onTimestampRevealChanged: (ThreadChatDragValue) -> Void
    let onTimestampRevealEnded: (ThreadChatDragValue) -> Void
    @ViewBuilder let row: (String) -> Row

    func makeCoordinator() -> ThreadChatListController {
        ThreadChatListController()
    }

    func makeUIView(context: Context) -> UITableView {
        context.coordinator.tableView
    }

    func updateUIView(_: UITableView, context: Context) {
        let controller = context.coordinator
        let row = row
        controller.rowConfiguration = { id in
            UIHostingConfiguration { row(id).rotationEffect(.degrees(180)) }
                .minSize(width: 0, height: 0)
                .margins(.all, 0)
        }
        controller.olderMessages = olderMessages
        controller.canOpenMenu = canOpenMenu
        controller.onOpenMenu = onOpenMenu
        controller.tableView.onOffsetChange = onOffsetChange
        controller.onTimestampRevealChanged = onTimestampRevealChanged
        controller.onTimestampRevealEnded = onTimestampRevealEnded
        controller.update(sections: sections, scrollRequest: scrollRequest, bottomInset: bottomInset)
    }
}

/// The list's table, turned upside down so its newest row sits on the frame's bottom edge.
final class ThreadChatTableView: UITableView {
    /// Called at the first layout in a window with a height, which the opening scroll needs.
    var onFirstLayout: (() -> Void)?
    var onOffsetChange: (CGFloat) -> Void = { _ in }
    private(set) var hasLaidOutInWindow = false
    private var lastBottomEdge: CGFloat?
    private var reportedOffset: CGFloat?
    /// The table is inverted. Its lower edge, next to the oldest visible row, is
    /// the one that meets the navigation bar. This layer never takes touches.
    private let historyEdge: CAGradientLayer = {
        let fade = CAGradientLayer()
        let background = UIColor(Color.paeoniaBackgroundPrimary)
        fade.colors = [
            background.withAlphaComponent(0).cgColor,
            background.withAlphaComponent(PaeoniaShade.medium.rawValue).cgColor,
            background.cgColor
        ]
        fade.locations = [0, 0.46, 1]
        fade.zPosition = 1
        return fade
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A table laid out before it had a window gets another layout, so `onFirstLayout` comes.
        if !hasLaidOutInWindow, window != nil { setNeedsLayout() }
    }

    override func layoutSubviews() {
        // When an interactive keyboard dismissal moves the bottom edge under the finger, the rows
        // already follow the keyboard, so the pan must not scroll them as well. The on-screen edge
        // is tracked rather than the height, so a resize at the top is left alone.
        let bottomEdge = convert(bounds, to: nil).maxY
        if isTracking, let lastBottomEdge, bottomEdge != lastBottomEdge {
            contentOffset.y = max(contentOffset.y - (bottomEdge - lastBottomEdge), -adjustedContentInset.top)
        }
        lastBottomEdge = bottomEdge
        super.layoutSubviews()
        updateHistoryEdge()
        // Folding a group of games can shorten the list and bring its newest
        // message into view without a scroll callback. Check after UIKit has
        // finished laying out, before leaving the down arrow over the last row.
        if visibleOffset != reportedOffset {
            DispatchQueue.main.async { [weak self] in self?.reportOffset() }
        }
        if !hasLaidOutInWindow, window != nil, bounds.height > 0 {
            hasLaidOutInWindow = true
            onFirstLayout?()
        }
    }

    private var visibleOffset: CGFloat {
        min(contentOffset.y, contentSize.height + adjustedContentInset.bottom - bounds.height)
    }

    func reportOffset() {
        let offset = visibleOffset
        guard reportedOffset != offset else { return }
        reportedOffset = offset
        onOffsetChange(offset)
    }

    /// Fade only content that continues beyond the screen. The first date and
    /// short conversations stay fully visible at rest, including during bounce.
    private func updateHistoryEdge() {
        let remaining = contentSize.height + adjustedContentInset.bottom - bounds.maxY
        let height = min(PaeoniaSpacing.space24, bounds.height, remaining)
        guard height > 0 else {
            if historyEdge.superlayer != nil { historyEdge.removeFromSuperlayer() }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if historyEdge.superlayer == nil { layer.addSublayer(historyEdge) }
        historyEdge.frame = CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
        CATransaction.commit()
    }

    /// Updates header and footer heights without a reload. Unanimated, because an animated update
    /// animates the bounds while a fling may still be moving them. It can call `scrollViewDidScroll`,
    /// which starts the next page when the list is still near its oldest row.
    func relayoutHeadersFooters(_ changes: () -> Void = {}) {
        UIView.performWithoutAnimation {
            beginUpdates()
            changes()
            endUpdates()
        }
    }
}
