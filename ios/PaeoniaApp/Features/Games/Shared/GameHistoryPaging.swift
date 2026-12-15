import Foundation

/// A whole server page can belong to a lost epoch. An empty list has
/// no last row to trigger paging, so follow its server cursor here.
nonisolated enum GameHistoryPaging {
    static func load<Page: Sendable>(
        before: Int?,
        encryption: PaeoniaEncryption,
        status: (Page) -> (empty: Bool, next: Int?),
        request: (Int?) async throws -> Page
    ) async throws -> Page {
        let generation = encryption.accessGeneration
        var cursor = before
        while true {
            try Task.checkCancellation()
            guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
            let page = try await request(cursor)
            try Task.checkCancellation()
            guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
            let (empty, next) = status(page)
            guard let next else { return page }
            guard next > 0, cursor.map({ next < $0 }) ?? true else { throw ContentProtectionError.malformed }
            guard empty else { return page }
            cursor = next
        }
    }
}
