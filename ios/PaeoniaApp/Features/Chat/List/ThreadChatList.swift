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
        controller.onOffsetChange = onOffsetChange
        controller.onTimestampRevealChanged = onTimestampRevealChanged
        controller.onTimestampRevealEnded = onTimestampRevealEnded
        controller.update(sections: sections, scrollRequest: scrollRequest, bottomInset: bottomInset)
    }
}

/// The list's table, turned upside down so its newest row sits on the frame's bottom edge.
final class ThreadChatTableView: UITableView {
    /// Called at the first layout in a window with a height, which the opening scroll needs.
    var onFirstLayout: (() -> Void)?
    private(set) var hasLaidOutInWindow = false
    private var lastBottomEdge: CGFloat?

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
        if !hasLaidOutInWindow, window != nil, bounds.height > 0 {
            hasLaidOutInWindow = true
            onFirstLayout?()
        }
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
