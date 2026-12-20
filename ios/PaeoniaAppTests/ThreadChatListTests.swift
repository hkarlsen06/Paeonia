import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// The chat list's table behaviors the owner's ExyteChat fork fixed, on a real table with
/// 44-point rows in a 200-point window. The table is upside down: offset 0 shows the newest row.
@MainActor
struct ThreadChatListTests {
    @Test func anExplicitScrollSurvivesADeferredBottomAnchor() async throws {
        let list = try await ListFixture(rowCount: 40)

        list.controller.maintainBottomAnchorIfNeeded(wasPinnedToBottom: true)
        list.controller.performScrollTo(.oldest)
        let historyOffset = list.table.contentOffset.y
        #expect(historyOffset > 1_000)

        await nextMainTurn()
        #expect(abs(list.table.contentOffset.y - historyOffset) < 1)
    }

    @Test func touchingBeforeLayoutCancelsOnlyTheAutomaticOpeningPosition() async throws {
        let list = try await ListFixture(rowCount: 40)
        list.table.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        list.update(scrollRequest: ThreadChatScrollRequest(
            target: .oldest, openingInteraction: AppInteraction.generation
        ))
        AppInteraction.advance()
        await nextMainTurn()
        #expect(list.table.contentOffset.y == 400)

        list.update(scrollRequest: ThreadChatScrollRequest(target: .oldest))
        await nextMainTurn()
        #expect(list.table.contentOffset.y > 1_000)
    }

    @Test func aPendingScrollSuppressesTheBottomAnchor() async throws {
        let list = try await ListFixture(rowCount: 40)
        list.table.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        list.update(scrollRequest: ThreadChatScrollRequest(target: .oldest))

        list.controller.maintainBottomAnchorIfNeeded(wasPinnedToBottom: true)

        #expect(list.table.contentOffset.y == 400)
    }

    @Test func aNewScrollRequestSuppressesADeferredBottomAnchor() async throws {
        let list = try await ListFixture(rowCount: 40)
        list.controller.maintainBottomAnchorIfNeeded(wasPinnedToBottom: true)
        list.table.setContentOffset(CGPoint(x: 0, y: 400), animated: false)

        // A row the list doesn't have, so applying the request moves nothing by itself.
        list.update(scrollRequest: ThreadChatScrollRequest(target: .row("missing")))
        await nextMainTurn()

        #expect(list.table.contentOffset.y == 400)
    }

    @Test func rowsArrivingAtBothEndsKeepTheReadRowInPlace() async throws {
        let list = try await ListFixture(rowCount: 40)
        list.table.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        let anchor = try #require(list.table.indexPathsForVisibleRows?.first)
        let anchorID = list.ids[anchor.row]
        let screenY = list.table.rectForRow(at: anchor).minY - list.table.contentOffset.y

        list.update(ids: ["newest"] + list.ids + (0..<20).map { "older-\($0)" })
        await nextMainTurn()

        let moved = try #require(list.controller.indexPath(of: anchorID))
        #expect(moved.row == anchor.row + 1)
        #expect(abs(list.table.rectForRow(at: moved).minY - list.table.contentOffset.y - screenY) < 0.5)
    }

    @Test func aLoadThatChangesNothingWaitsForTheNextDrag() async throws {
        let list = try await ListFixture(rowCount: 3)
        var loads = 0
        list.controller.olderMessages = ThreadChatOlderMessages(hasMore: true, triggerDistance: 100) { loads += 1 }

        list.controller.scrollViewDidScroll(list.table)
        await settle()
        #expect(loads == 1)

        list.controller.scrollViewDidScroll(list.table)
        await settle()
        #expect(loads == 1)

        list.controller.scrollViewWillBeginDragging(list.table)
        list.controller.scrollViewDidScroll(list.table)
        await settle()
        #expect(loads == 2)
    }

    @Test func updatesBeforeTheTableChangesApplyOnceWithTheLatestRows() async throws {
        let list = try await ListFixture(rowCount: 3)

        list.update(ids: ["between"] + list.ids)
        list.update(ids: ["latest"] + list.ids.dropFirst())
        #expect(list.table.numberOfRows(inSection: 0) == 3)

        await nextMainTurn()
        #expect(list.table.numberOfRows(inSection: 0) == 4)
        #expect(list.built.contains("latest"))
        #expect(!list.built.contains("between"))
    }
}

@MainActor
private final class ListFixture {
    let controller = ThreadChatListController()
    private(set) var ids: [String]
    /// Every row id the table asked a cell for.
    private(set) var built: [String] = []
    private let window: UIWindow

    var table: UITableView { controller.tableView }

    init(rowCount: Int) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        ids = (0..<rowCount).map { "row-\($0)" }
        controller.rowConfiguration = { [unowned self] id in
            built.append(id)
            var configuration = UIListContentConfiguration.cell()
            configuration.text = id
            return configuration
        }
        table.rowHeight = 44
        table.estimatedRowHeight = 44
        table.frame = window.bounds
        window.addSubview(table)
        update()
        table.layoutIfNeeded()
        await nextMainTurn()
    }

    func update(ids: [String]? = nil, scrollRequest: ThreadChatScrollRequest? = nil) {
        if let ids { self.ids = ids }
        let items = self.ids.map { ThreadChatListItem(id: $0, version: 0) }
        controller.update(
            sections: [ThreadChatListSection(day: Date(timeIntervalSince1970: 0), items: items)],
            scrollRequest: scrollRequest,
            bottomInset: 0
        )
    }
}

@MainActor
private func nextMainTurn() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

/// Lets a started page load run to its end.
@MainActor
private func settle() async {
    for _ in 0..<5 { await nextMainTurn() }
}
