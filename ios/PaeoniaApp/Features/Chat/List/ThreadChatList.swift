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
            UIHostingConfiguration {
                row(id)
                    .labelStyle(ThreadChatLabelStyle())
                    .rotationEffect(.degrees(180))
            }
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
    private var reading: ReadingPosition?
    private var resizeInteraction: Int?
    private var heldOffset: CGFloat?
    /// Pictures of the rows on their way out over the top (`moveNewest(to:)`).
    private var leavingRows: [UIView] = []
    /// The table is inverted. Its lower edge, next to the oldest visible row, is
    /// the one that meets the navigation bar. These views never take touches.
    private let historyEdge = EdgeFade(opaqueAtEnd: true)
    /// The table's upper edge is above the home indicator, where rows that scroll away under the
    /// composer would end in a straight cut below it.
    private let newestEdge = EdgeFade(opaqueAtEnd: false)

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
        keepReadingPosition()
        updateEdges()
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

    var visibleOffset: CGFloat {
        min(contentOffset.y, contentSize.height + adjustedContentInset.bottom - bounds.height)
            + adjustedContentInset.top
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        forgetReadingPosition()
        return super.accessibilityScroll(direction)
    }

    func reportOffset() {
        let offset = visibleOffset
        guard reportedOffset != offset else { return }
        reportedOffset = offset
        onOffsetChange(offset)
    }

    /// Follows a new inset with the newest row, in the animation that changes it, such as the
    /// keyboard's. UIKit drops the rows that end above the table before anything has moved, which
    /// emptied the top of the chat for the whole movement, so pictures of them leave with the others.
    func moveNewest(to offset: CGFloat) {
        let start = bounds.minY
        let duration = UIView.inheritedAnimationDuration
        // A reply's preview grows in small steps of its own while the keyboard still moves.
        if duration > 0 {
            leavingRows.forEach { $0.removeFromSuperview() }
            leavingRows = []
        }
        if duration > 0, offset < start {
            let top = offset + bounds.height
            let footers = (0..<numberOfSections).compactMap(footerView(forSection:))
            UIView.performWithoutAnimation {
                leavingRows = (visibleCells + footers).filter { $0.frame.minY >= top }.compactMap(leavePicture(of:))
            }
            let pictures = leavingRows
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                pictures.forEach { $0.removeFromSuperview() }
                // A newer movement has pictures of its own by now.
                if self?.leavingRows == pictures { self?.leavingRows = [] }
            }
        }
        contentOffset.y = offset
        guard duration > 0 else { return }
        // The fades keep their place on screen, so they move with the bounds.
        updateEdges(from: start)
    }

    private func leavePicture(of row: UIView) -> UIView? {
        guard let picture = row.snapshotView(afterScreenUpdates: false) else { return nil }
        picture.frame = row.frame
        picture.isUserInteractionEnabled = false
        insertSubview(picture, at: 0)
        return picture
    }

    /// Fade only content that continues beyond the list. The first date and
    /// short conversations stay fully visible at rest, including during bounce.
    /// `start` is where the bounds were before an animation that is moving them now.
    private func updateEdges(from start: CGFloat? = nil) {
        let older = min(
            PaeoniaSpacing.space24, bounds.height, contentSize.height + adjustedContentInset.bottom - bounds.maxY)
        place(historyEdge, y: bounds.maxY - older, height: older, from: start)
        place(newestEdge, y: bounds.minY, height: min(PaeoniaSpacing.space24, bounds.height, bounds.minY), from: start)
    }

    private func place(_ edge: EdgeFade, y: CGFloat, height: CGFloat, from start: CGFloat?) {
        guard height > 0 else {
            if edge.superview != nil { edge.removeFromSuperview() }
            return
        }
        let frame = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
        UIView.performWithoutAnimation {
            if edge.superview == nil { addSubview(edge) }
            edge.frame = frame.offsetBy(dx: 0, dy: start.map { $0 - bounds.minY } ?? 0)
        }
        if start != nil { edge.frame = frame }
    }

    private final class EdgeFade: UIView {
        override static var layerClass: AnyClass { CAGradientLayer.self }

        init(opaqueAtEnd: Bool) {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            guard let fade = layer as? CAGradientLayer else { return }
            let background = UIColor(Color.paeoniaBackgroundPrimary)
            fade.colors = [
                background.withAlphaComponent(0).cgColor,
                background.withAlphaComponent(PaeoniaShade.medium.rawValue).cgColor,
                background.cgColor
            ]
            fade.locations = [0, 0.46, 1]
            fade.startPoint = CGPoint(x: 0.5, y: opaqueAtEnd ? 0 : 1)
            fade.endPoint = CGPoint(x: 0.5, y: opaqueAtEnd ? 1 : 0)
            fade.zPosition = 1
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }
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

// MARK: - Reading earlier messages

extension ThreadChatTableView {
    private struct ReadingPosition {
        let row: IndexPath
        let fraction: CGFloat
        let width: CGFloat
        let textSize: UIContentSizeCategory
        let center: CGFloat
    }

    /// The list controller handles row changes and explicit scrolls. A new
    /// list can have a different message at the same index.
    func forgetReadingPosition() {
        reading = nil
        resizeInteraction = nil
        heldOffset = nil
    }

    /// Keeps the message halfway up where it is until something scrolls the chat. After a jump or a
    /// reload the table has only guessed the heights of the rows it skipped. VoiceOver can make it
    /// measure them all, which would move the chat to other messages.
    func holdReadingPosition() {
        guard !isDragging, !isTracking, !isDecelerating else { return }
        layoutIfNeeded()
        rememberReadingPosition()
        if reading != nil { heldOffset = contentOffset.y }
    }

    /// When the lines wrap again, keep the same part of the message halfway
    /// between the composer and the top of the chat. Leave the newest row
    /// to the table's ordinary bottom anchor.
    private func keepReadingPosition() {
        let isResized = resizeInteraction != nil || reading?.width != bounds.width
            || reading?.textSize != traitCollection.preferredContentSizeCategory
        guard let reading, !isDragging, !isTracking, !isDecelerating, !isScrollAnimating,
              isResized || heldOffset == contentOffset.y else {
            rememberReadingPosition()
            return
        }
        // Row estimates can be replaced over several layout passes. The
        // first new touch or scroll request ends this adjustment.
        if isResized, resizeInteraction == nil { resizeInteraction = AppInteraction.generation }
        guard !isResized || resizeInteraction == AppInteraction.generation,
              reading.row.section < numberOfSections,
              reading.row.row < numberOfRows(inSection: reading.row.section) else {
            forgetReadingPosition()
            return
        }
        let rect = rectForRow(at: reading.row)
        let target = rect.minY + reading.fraction * rect.height - (isResized ? visibleCenter : reading.center)
        let limit = contentSize.height + adjustedContentInset.bottom - bounds.height
        let y = max(-adjustedContentInset.top, min(limit, target))
        if abs(y - contentOffset.y) > 0.5 { contentOffset.y = y }
        if heldOffset != nil { heldOffset = contentOffset.y }
    }

    private var visibleCenter: CGFloat {
        (bounds.height + adjustedContentInset.top - adjustedContentInset.bottom) / 2
    }

    private func rememberReadingPosition() {
        forgetReadingPosition()
        guard visibleOffset > 1, bounds.height > adjustedContentInset.top + adjustedContentInset.bottom else { return }
        let point = CGPoint(x: bounds.midX, y: bounds.minY + visibleCenter)
        guard let row = indexPathForRow(at: point) else { return }
        let rect = rectForRow(at: row)
        guard rect.height > 0 else { return }
        reading = ReadingPosition(
            row: row, fraction: (point.y - rect.minY) / rect.height,
            width: bounds.width, textSize: traitCollection.preferredContentSizeCategory, center: visibleCenter
        )
    }
}

extension ThreadChatTableView {
    /// A short result at the bottom opens from its heading. Farther up the
    /// chat or with very large type, the whole result may not fit on screen.
    /// Keep the heading in view without starting a second scroll animation.
    func toggleGameRows(from start: IndexPath, to end: IndexPath, opening: Bool, pinned: Bool) {
        let rows = (start.row..<end.row).map { IndexPath(row: $0, section: start.section) }
        let heading = opening ? end : start
        func update(_ animation: RowAnimation) {
            if opening {
                insertRows(at: rows, with: animation)
            } else {
                deleteRows(at: rows, with: animation)
            }
            reconfigureRows(at: [heading])
        }

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if pinned, start.section == 0, start.row == 0, !reduceMotion,
           !traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            // The table is inverted. Revealing the score from its top
            // keeps the moving headings clear of the score beneath them.
            update(.top)
            return
        }
        let oldTop = rectForRow(at: opening ? start : end).maxY - bounds.minY
        UIView.transition(with: self, duration: reduceMotion ? 0 : PaeoniaMotion.motionFast,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            UIView.performWithoutAnimation {
                update(.none)
                // The table estimates the height of offscreen rows until
                // scrolling to them. Measure the heading before placing it.
                if opening { self.scrollToRow(at: heading, at: .bottom, animated: false) }
                self.layoutIfNeeded()
                self.keepGameVisible(heading: heading, last: start, oldTop: oldTop)
            }
        }
    }

    private func keepGameVisible(heading: IndexPath, last: IndexPath, oldTop: CGFloat) {
        let upperEdge = bounds.height - adjustedContentInset.bottom
        let lowerEdge = adjustedContentInset.top
        let top = rectForRow(at: heading).maxY
        let height = top - rectForRow(at: last).minY
        // Move up only as far as the score needs, stopping at the top of the panel.
        let target = top - min(upperEdge, max(oldTop, height + lowerEdge))
        contentOffset.y = max(-lowerEdge, min(target, contentSize.height - upperEdge))
    }
}

/// In a table a plain `Label` gets the wide icon column of a list row, which has no place in a bubble.
private struct ThreadChatLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            configuration.icon
                .accessibilityHidden(true)
            configuration.title
        }
    }
}
