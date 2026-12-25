import Foundation

/// One page of a game's history as the server sends it, newest first.
nonisolated protocol GameHistoryListPage {
    associatedtype Item: Identifiable, Equatable, Sendable

    var items: [Item] { get }
    /// The cursor for the next page. Nil on the last one.
    var nextCursor: Int? { get }
    /// The item's place in the couple's history. The cursor counts in these.
    static func number(of item: Item) -> Int
}

/// The items of one filter ("All" or "Starred") that a history screen has loaded
/// so far, newest first, and where the next page starts.
nonisolated struct GameHistoryListing<Page: GameHistoryListPage>: Equatable, Sendable {
    var items: [Page.Item] = []
    /// The cursor for the next page. Nil when there are no more items.
    var nextCursor: Int?
    /// The cache or the server has answered, even if the answer is no items.
    var hasLoaded = false
    /// Why the last try to load the first page failed. Nil after a good read.
    var failure: PaeoniaFailure?
    var isLoadingMore = false
    var loadMoreFailed = false

    var hasMore: Bool {
        nextCursor != nil
    }

    /// Takes the first page of a fresh read. A listing that was never paged past
    /// its first page is replaced. One the person scrolled further keeps the
    /// older items it has, so a refresh does not throw away their place. That
    /// only works when the new page reaches the items already here. After many
    /// new items there would be a gap the cursor never comes back to, so the
    /// listing starts over from the new page.
    mutating func refresh(with page: Page, pageSize: Int) {
        let wasPaged = items.count > pageSize
        if wasPaged, page.nextCursor != nil, let oldest = page.items.last.map(Page.number(of:)),
           let newestKnown = items.first.map(Page.number(of:)), oldest <= newestKnown {
            let older = items.filter { Page.number(of: $0) < oldest }
            items = page.items + older
        } else {
            items = page.items
            nextCursor = page.nextCursor
        }
        hasLoaded = true
        failure = nil
    }

    /// Adds an older page. An item that is already here is not added twice.
    mutating func append(_ page: Page) {
        let known = Set(items.map(\.id))
        items += page.items.filter { !known.contains($0.id) }
        nextCursor = page.nextCursor
        loadMoreFailed = false
    }
}
