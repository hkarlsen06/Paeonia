import Observation

/// Whether to show the Admin row. The server checks admin access again on every
/// admin call, so this only hides the row. It fails closed: any error hides it.
@Observable
package final class AdminAccessModel {
    package private(set) var isAdmin = false

    private let gateway: (any AdminGateway)?

    package init(gateway: (any AdminGateway)?) {
        self.gateway = gateway
    }

    package func refresh() async {
        guard let gateway else {
            isAdmin = false
            return
        }
        do {
            let result = try await gateway.loadIsAdmin()
            guard !Task.isCancelled else {
                return
            }
            isAdmin = result
        } catch {
            // A cancelled check says nothing about the account. Keep what we knew.
            guard AdminFailure(error) != .cancelled else {
                return
            }
            isAdmin = false
        }
    }
}
