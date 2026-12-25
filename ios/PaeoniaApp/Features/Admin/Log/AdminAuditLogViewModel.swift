import Observation

@Observable
final class AdminAuditLogViewModel {
    package private(set) var entries = [AdminAuditEntry]()
    /// True once a read succeeded.
    package private(set) var hasLoaded = false
    package private(set) var loadFailure: PaeoniaFailure?
    package private(set) var notice: AdminNotice?

    private let gateway: any AdminGateway

    package init(gateway: any AdminGateway) {
        self.gateway = gateway
    }

    package func load() async {
        do {
            let result = try await gateway.loadAuditLog(targetUserID: nil)
            guard !Task.isCancelled else {
                return
            }
            entries = result
            hasLoaded = true
            loadFailure = nil
        } catch {
            guard !Task.isCancelled, let failure = AdminNotice(loadError: error) else {
                return
            }
            notice = failure
            loadFailure = PaeoniaFailure(error)
        }
    }

    package func dismissNotice() {
        notice = nil
    }
}
