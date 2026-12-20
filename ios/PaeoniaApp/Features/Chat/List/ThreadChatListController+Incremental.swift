import UIKit

// MARK: - Incremental updates

extension ThreadChatListController {
    private struct IncrementalPlan {
        var deletions: [IndexPath] = []
        var insertions: [IndexPath] = []
        var reconfigures: [IndexPath] = []
        var structuralCount: Int { deletions.count + insertions.count }

        /// Inserted rows already have their new content.
        mutating func record(_ diff: CollectionDifference<String>, section: Int) -> Set<Int> {
            var insertedRows = Set<Int>()
            for change in diff {
                switch change {
                case let .remove(offset, _, _):
                    deletions.append(IndexPath(row: offset, section: section))
                case let .insert(offset, _, _):
                    insertions.append(IndexPath(row: offset, section: section))
                    insertedRows.insert(offset)
                }
            }
            return insertedRows
        }
    }

    /// Applies small in-place version changes or single-end row inserts/deletes without
    /// tearing down every visible SwiftUI cell via `reloadData()`.
    func tryIncrementalUpdate(wasPinned: Bool) -> Bool {
        guard let plan = makeIncrementalPlan(wasPinned: wasPinned) else { return false }
        applyIncrementalPlan(plan, wasPinned: wasPinned)
        return true
    }

    private func makeIncrementalPlan(wasPinned: Bool) -> IncrementalPlan? {
        guard Self.haveSameDays(sections, latestSections) else { return nil }
        var plan = IncrementalPlan()
        for sectionIndex in sections.indices {
            let oldItems = sections[sectionIndex].items
            let newItems = latestSections[sectionIndex].items
            guard oldItems != newItems else { continue }
            guard appendSectionDiff(
                oldItems: oldItems, newItems: newItems, section: sectionIndex,
                allowStructural: wasPinned || hasPendingRequest, into: &plan
            ) else { return nil }
        }
        return plan
    }

    private func appendSectionDiff(
        oldItems: [ThreadChatListItem],
        newItems: [ThreadChatListItem],
        section: Int,
        allowStructural: Bool,
        into plan: inout IncrementalPlan
    ) -> Bool {
        if appendSameIDsDiff(oldItems: oldItems, newItems: newItems, section: section, into: &plan) {
            return true
        }
        // While scrolled up in history, structural changes rely on `reloadPreservingVisibleAnchor`
        // so the reading position never shifts when rows arrive at either end.
        guard allowStructural else { return false }
        if appendSingleNewestEndDiff(oldItems: oldItems, newItems: newItems, section: section, into: &plan) {
            return true
        }
        let oldIDs = oldItems.map(\.id)
        let newIDs = newItems.map(\.id)
        let diff = newIDs.difference(from: oldIDs)
        guard plan.structuralCount + diff.removals.count + diff.insertions.count <= 20 else { return false }
        let insertedRows = plan.record(diff, section: section)
        let oldVersions = Dictionary(uniqueKeysWithValues: oldItems.map { ($0.id, $0.version) })
        for (row, item) in newItems.enumerated() where !insertedRows.contains(row) {
            if let oldVersion = oldVersions[item.id], oldVersion != item.version {
                plan.reconfigures.append(IndexPath(row: row, section: section))
            }
        }
        return true
    }

    private func appendSameIDsDiff(
        oldItems: [ThreadChatListItem],
        newItems: [ThreadChatListItem],
        section: Int,
        into plan: inout IncrementalPlan
    ) -> Bool {
        guard oldItems.count == newItems.count,
              oldItems.indices.allSatisfy({ oldItems[$0].id == newItems[$0].id })
        else { return false }
        for row in oldItems.indices where oldItems[row].version != newItems[row].version {
            plan.reconfigures.append(IndexPath(row: row, section: section))
        }
        return true
    }

    /// Fast path for the two dominant live-chat mutations: a single newest-end insert
    /// (typing indicator appearing / new message) or delete (typing indicator vanishing).
    private func appendSingleNewestEndDiff(
        oldItems: [ThreadChatListItem],
        newItems: [ThreadChatListItem],
        section: Int,
        into plan: inout IncrementalPlan
    ) -> Bool {
        if newItems.count == oldItems.count + 1,
           oldItems.indices.allSatisfy({ oldItems[$0].id == newItems[$0 + 1].id }) {
            plan.insertions.append(IndexPath(row: 0, section: section))
            for row in oldItems.indices where oldItems[row].version != newItems[row + 1].version {
                plan.reconfigures.append(IndexPath(row: row + 1, section: section))
            }
            return true
        }
        if oldItems.count == newItems.count + 1,
           newItems.indices.allSatisfy({ oldItems[$0 + 1].id == newItems[$0].id }) {
            plan.deletions.append(IndexPath(row: 0, section: section))
            for row in newItems.indices where oldItems[row + 1].version != newItems[row].version {
                plan.reconfigures.append(IndexPath(row: row, section: section))
            }
            return true
        }
        return false
    }

    private func applyIncrementalPlan(_ plan: IncrementalPlan, wasPinned: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let hasStructural = !plan.deletions.isEmpty || !plan.insertions.isEmpty
        UIView.performWithoutAnimation {
            if !hasStructural {
                commitLatestSections()
                reconfigureVisibleRows(plan.reconfigures)
            } else {
                tableView.performBatchUpdates {
                    commitLatestSections()
                    if !plan.deletions.isEmpty { tableView.deleteRows(at: plan.deletions, with: .none) }
                    if !plan.insertions.isEmpty { tableView.insertRows(at: plan.insertions, with: .none) }
                }
                for indexPath in plan.reconfigures {
                    if let cell = tableView.cellForRow(at: indexPath), let item = item(at: indexPath) {
                        cell.contentConfiguration = rowConfiguration(item.id)
                    }
                }
            }
        }
        if hasStructural {
            maintainBottomAnchorIfNeeded(wasPinnedToBottom: wasPinned)
        }
        CATransaction.commit()
    }

    private func reconfigureVisibleRows(_ reconfigures: [IndexPath]) {
        guard !reconfigures.isEmpty else { return }
        let visible = Set(tableView.indexPathsForVisibleRows ?? [])
        let visibleChanged = reconfigures.filter { visible.contains($0) }
        if !visibleChanged.isEmpty {
            tableView.reconfigureRows(at: visibleChanged)
        }
    }
}
