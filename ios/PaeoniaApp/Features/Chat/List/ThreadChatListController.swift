// Derived from exyte/Chat's UIList (MIT licence, Copyright (c) 2019 exyte).

import SwiftUI
import UIKit

/// Owns the chat list's table: applies SwiftUI's updates, keeps the reading position, scrolls,
/// loads older pages and hands the held row to the menu.
final class ThreadChatListController: NSObject {
    let tableView = ThreadChatTableView(frame: .zero, style: .grouped)

    var rowConfiguration: (String) -> any UIContentConfiguration = { _ in UIListContentConfiguration.cell() }
    var olderMessages: ThreadChatOlderMessages?
    var canOpenMenu: (String) -> Bool = { _ in false }
    var onOpenMenu: (ThreadChatMenuSource) -> Void = { _ in }
    var onTimestampRevealChanged: (ThreadChatDragValue) -> Void = { _ in }
    var onTimestampRevealEnded: (ThreadChatDragValue) -> Void = { _ in }

    /// What the table shows. SwiftUI's latest sections wait in `latestSections` for the next apply.
    private(set) var sections: [ThreadChatListSection] = []
    var latestSections: [ThreadChatListSection] = []
    private var latestRequest: ThreadChatScrollRequest?
    private var appliedRequestID: UUID?
    private var latestBottomInset: CGFloat = 0
    private var isApplyScheduled = false

    /// Set from SwiftUI's update until the table has applied it, so a scroll meanwhile loads no page.
    var updateInProgress = false
    /// Bumped by every explicit scroll, so a deferred bottom anchor from an earlier reload can't undo it.
    private var bottomAnchorGeneration = 0
    var olderLoadInProgress = false
    /// A load that changed nothing waits for the next drag. Otherwise the relayout after it calls
    /// `scrollViewDidScroll`, which loads again, forever.
    var olderLoadWaitsForDrag = false

    var timestampRevealPassedMinimumDistance = false

    /// The row the open menu has lifted out of the chat.
    var hiddenRowID: String? {
        didSet {
            for indexPath in tableView.indexPathsForVisibleRows ?? [] {
                tableView.cellForRow(at: indexPath)?.alpha = alpha(ofRow: item(at: indexPath)?.id)
            }
        }
    }

    private static let rowReuseID = "Row"
    private static let dayReuseID = "Day"

    override init() {
        super.init()
        tableView.transform = CGAffineTransform(rotationAngle: .pi)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.rowReuseID)
        tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: Self.dayReuseID)
        tableView.backgroundColor = UIColor(Color.paeoniaBackgroundPrimary)
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        // This table is upside down. Its history gradient already marks
        // the upper edge. A system effect can cover the visible messages
        // while the keyboard and the attachment drawer trade places.
        tableView.topEdgeEffect.isHidden = true
        tableView.bottomEdgeEffect.isHidden = true
        // SwiftUI already measures the composer and keyboard together.
        // On this inverted table a temporary inset under the navigation
        // bar would move the newest message away from the field.
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.scrollsToTop = false
        tableView.keyboardDismissMode = .interactive
        tableView.sectionHeaderTopPadding = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.tableFooterView = UIView(frame: .zero)
        tableView.onFirstLayout = { [weak self] in self?.scheduleApply() }
        installGestures()
    }

    // MARK: - Updates

    /// Takes SwiftUI's latest state. The rows change on the next main-queue turn, once for
    /// however many updates arrive before it, so a reload never runs inside SwiftUI's update.
    /// The inset changes at once, so the newest row never slips behind the composer for a frame.
    func update(sections: [ThreadChatListSection], scrollRequest: ThreadChatScrollRequest?, bottomInset: CGFloat) {
        if let scrollRequest, scrollRequest.id != latestRequest?.id { bottomAnchorGeneration += 1 }
        latestSections = sections
        latestRequest = scrollRequest
        latestBottomInset = bottomInset
        if tableView.hasLaidOutInWindow { applyBottomInset() }
        guard sections != self.sections || hasPendingRequest else { return }
        updateInProgress = true
        scheduleApply()
    }

    var hasPendingRequest: Bool {
        latestRequest.map { $0.id != appliedRequestID } ?? false
    }

    func commitLatestSections() {
        sections = latestSections
    }

    private func scheduleApply() {
        guard !isApplyScheduled else { return }
        isApplyScheduled = true
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    private func apply() {
        isApplyScheduled = false
        // The opening scroll needs real bounds. `onFirstLayout` schedules this again.
        guard tableView.hasLaidOutInWindow else { return }
        applyBottomInset()
        let request = hasPendingRequest ? latestRequest : nil
        let changesSections = latestSections != sections
        guard changesSections || request != nil else {
            updateInProgress = false
            return
        }
        tableView.forgetReadingPosition()
        if request == nil, updateGameRows() {
            updateInProgress = false
            return
        }
        let sectionDaysChanged = changesSections && !Self.haveSameDays(sections, latestSections)
        if changesSections { reload() }
        if let request {
            appliedRequestID = request.id
            if request.openingInteraction == nil
                || (request.openingInteraction == AppInteraction.generation && canAdjustBottomAnchor) {
                performScrollTo(request.target)
            }
        }
        if sectionDaysChanged {
            tableView.relayoutHeadersFooters {
                updateInProgress = false
                olderLoadInProgress = false
                olderLoadWaitsForDrag = false
            }
        } else {
            updateInProgress = false
            olderLoadInProgress = false
            olderLoadWaitsForDrag = false
        }
    }

    /// Animate game updates in place. Drags, pagination and messages keep the usual anchor.
    private func updateGameRows() -> Bool {
        guard canAdjustBottomAnchor, !olderLoadInProgress,
              sections.count == latestSections.count else { return false }
        let days = sections.indices.filter { sections[$0] != latestSections[$0] }
        guard days.count == 1, let section = days.first,
              sections[section].day == latestSections[section].day else { return false }
        let old = sections[section].items
        let new = latestSections[section].items
        guard old.count == new.count else {
            return toggleGameRows(from: old, to: new, section: section)
        }
        let changed = old.indices.filter { old[$0] != new[$0] }
        guard !UIAccessibility.isReduceMotionEnabled else { return false }
        for row in changed {
            let id = old[row].id
            guard id == new[row].id, id.hasPrefix(ThreadChatProjection.gameResultRowPrefix)
                || id.hasPrefix(ThreadChatProjection.gameRunRowPrefix) else { return false }
        }
        sections = latestSections
        tableView.reconfigureRows(at: changed.map { IndexPath(row: $0, section: section) })
        return true
    }

    /// Newest first. Both the games in a run and the score of one game sit
    /// immediately before their heading. Only animate one change at a time.
    private func toggleGameRows(from old: [ThreadChatListItem], to new: [ThreadChatListItem], section: Int) -> Bool {
        let opens = new.count > old.count
        let (closed, open) = opens ? (old, new) : (new, old)
        guard let start = closed.indices.first(where: { closed[$0] != open[$0] }) else { return false }
        let heading = closed[start].id
        let end = start + open.count - closed.count
        let isRun = heading.hasPrefix(ThreadChatProjection.gameRunRowPrefix)
        let isScore = end == start + 1 && open[start].id == ThreadChatProjection.gameDetailsRowID(for: heading)
        guard isRun || isScore, open[end].id == heading,
              open[start..<end].allSatisfy({ $0.id.hasPrefix(ThreadChatProjection.gameResultRowPrefix) }),
              open.dropFirst(end + 1).elementsEqual(closed.dropFirst(start + 1)) else { return false }
        let closedHeading = IndexPath(row: start, section: section)
        let openHeading = IndexPath(row: end, section: section)
        let previous = opens ? closedHeading : openHeading
        guard tableView.indexPathsForVisibleRows?.contains(previous) == true else { return false }
        sections = latestSections
        tableView.toggleGameRows(from: closedHeading, to: openHeading, opening: opens, pinned: isPinnedToNewest)
        return true
    }

    private func applyBottomInset() {
        guard tableView.contentInset.top != latestBottomInset else { return }
        let wasPinned = isPinnedToNewest
        tableView.contentInset.top = latestBottomInset
        // The inverted table's newest row starts at zero. An animated
        // inset needs only an offset, without laying out the rows again.
        guard wasPinned, canAdjustBottomAnchor, !hasPendingRequest else { return }
        tableView.moveNewest(to: -tableView.adjustedContentInset.top)
    }

    static func haveSameDays(_ lhs: [ThreadChatListSection], _ rhs: [ThreadChatListSection]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in lhs.indices where lhs[index].day != rhs[index].day {
            return false
        }
        return true
    }

    private func reload() {
        let wasPinned = isPinnedToNewest
        if !sections.isEmpty, tryIncrementalUpdate(wasPinned: wasPinned) {
            return
        }
        // Scrolled up in history: keep the visible row where it is when rows arrive at either end.
        // An explicit scroll follows a pending request, and an empty table has nothing to anchor to.
        if !wasPinned, !hasPendingRequest, !sections.isEmpty {
            reloadPreservingVisibleAnchor()
            return
        }
        sections = latestSections
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            tableView.reloadData()
            tableView.layoutIfNeeded()
        }
        maintainBottomAnchorIfNeeded(wasPinnedToBottom: wasPinned)
        CATransaction.commit()
    }
}

extension ThreadChatListController {
    /// Reloads and moves the offset so the first visible row keeps its place on screen.
    private func reloadPreservingVisibleAnchor() {
        var anchor: (id: String, screenY: CGFloat)?
        if let first = tableView.indexPathsForVisibleRows?.first, let item = item(at: first) {
            anchor = (item.id, tableView.rectForRow(at: first).minY - tableView.contentOffset.y)
        }
        sections = latestSections

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        UIView.performWithoutAnimation {
            tableView.reloadData()
            tableView.layoutIfNeeded()
        }
        if let anchor, let indexPath = indexPath(of: anchor.id) {
            let offset = tableView.rectForRow(at: indexPath).minY - anchor.screenY
            // Setting the offset ends a fling, so it is left alone when the rows before the anchor
            // kept their height, as they do when older messages arrive.
            if abs(offset - tableView.contentOffset.y) > 0.5 {
                tableView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            }
        }
        tableView.holdReadingPosition()
    }
}

// MARK: - Scrolling

extension ThreadChatListController {
    private var isPinnedToNewest: Bool {
        tableView.visibleOffset <= 1
    }

    private var canAdjustBottomAnchor: Bool {
        !tableView.isDragging && !tableView.isTracking && !tableView.isDecelerating
    }

    private var hasRows: Bool {
        tableView.numberOfSections > 0 && tableView.numberOfRows(inSection: 0) > 0
    }

    /// Keeps the newest row in view after a reload, and once more on the next turn, when self-sizing
    /// rows have settled. A scroll request that arrives meanwhile wins.
    func maintainBottomAnchorIfNeeded(wasPinnedToBottom: Bool) {
        guard wasPinnedToBottom, !hasPendingRequest, canAdjustBottomAnchor else { return }
        let generation = bottomAnchorGeneration
        scrollToNewest()
        DispatchQueue.main.async { [weak self] in
            guard let self, bottomAnchorGeneration == generation, !hasPendingRequest, canAdjustBottomAnchor
            else { return }
            scrollToNewest()
        }
    }

    func performScrollTo(_ target: ThreadChatScrollRequest.Target) {
        bottomAnchorGeneration += 1
        switch target {
        case let .row(id):
            scrollToRow(id)
        case .newest:
            scrollToNewest()
        case .oldest:
            let lastSection = tableView.numberOfSections - 1
            guard lastSection >= 0 else { return }
            let lastRow = tableView.numberOfRows(inSection: lastSection) - 1
            guard lastRow >= 0 else { return }
            tableView.scrollToRow(at: IndexPath(row: lastRow, section: lastSection), at: .bottom, animated: false)
        }
    }

    private func scrollToNewest() {
        guard hasRows else { return }
        tableView.layoutIfNeeded()
        tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
    }

    /// Centers the row, including the score when opening a game from history.
    private func scrollToRow(_ id: String) {
        guard let indexPath = indexPath(of: id) else { return }
        let inset = tableView.adjustedContentInset
        let lowest = -inset.top
        let highest = tableView.contentSize.height - tableView.bounds.height + inset.bottom
        var frame = tableView.rectForRow(at: indexPath)
        if indexPath.row > 0, id.hasPrefix(ThreadChatProjection.gameResultRowPrefix) {
            let next = IndexPath(row: indexPath.row - 1, section: indexPath.section)
            if item(at: next)?.id == ThreadChatProjection.gameDetailsRowID(for: id) {
                frame = frame.union(tableView.rectForRow(at: next))
            }
        }
        let target = frame.midY - tableView.bounds.height / 2
        tableView.setContentOffset(CGPoint(x: 0, y: max(lowest, min(target, highest))), animated: false)
        tableView.holdReadingPosition()
    }

    // MARK: - Rows

    func item(at indexPath: IndexPath) -> ThreadChatListItem? {
        guard sections.indices.contains(indexPath.section) else { return nil }
        let items = sections[indexPath.section].items
        return items.indices.contains(indexPath.row) ? items[indexPath.row] : nil
    }

    func indexPath(of id: String) -> IndexPath? {
        for (section, day) in sections.enumerated() {
            if let row = day.items.firstIndex(where: { $0.id == id }) {
                return IndexPath(row: row, section: section)
            }
        }
        return nil
    }
}

extension ThreadChatListController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in _: UITableView) -> Int {
        sections.count
    }

    func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].items.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.rowReuseID, for: indexPath)
        cell.selectionStyle = .none
        cell.backgroundConfiguration = .clear()
        cell.contentConfiguration = rowConfiguration(sections[indexPath.section].items[indexPath.row].id)
        cell.contentView.backgroundColor = .clear
        return cell
    }

    /// Here and not where the cell is made, since the table can bring back a cell it kept.
    func tableView(_: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.alpha = alpha(ofRow: item(at: indexPath)?.id)
    }

    private func alpha(ofRow id: String?) -> CGFloat {
        id != nil && id == hiddenRowID ? 0 : 1
    }

    // Zero would mean the grouped style's default gap.
    func tableView(_: UITableView, heightForHeaderInSection _: Int) -> CGFloat {
        .leastNormalMagnitude
    }

    func tableView(_: UITableView, heightForFooterInSection _: Int) -> CGFloat {
        UITableView.automaticDimension
    }

    /// The day, above its rows on screen: a footer, because the table is upside down.
    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: Self.dayReuseID)
        let day = sections[section].day
        view?.contentConfiguration = UIHostingConfiguration {
            ThreadChatDateSeparator(date: day).rotationEffect(.degrees(180))
        }
        .minSize(width: 0, height: 0)
        .margins(.all, 0)
        view?.backgroundConfiguration = .clear()
        return view
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        olderLoadWaitsForDrag = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y
        tableView.reportOffset()
        guard !sections.isEmpty, !updateInProgress, !olderLoadInProgress, !olderLoadWaitsForDrag,
              let olderMessages, olderMessages.hasMore,
              offset >= scrollView.contentSize.height - scrollView.bounds.height - 1 - olderMessages.triggerDistance
        else { return }
        loadOlderMessages(olderMessages)
    }
}
