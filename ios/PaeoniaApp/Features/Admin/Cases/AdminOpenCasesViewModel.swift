import Foundation
import Observation

/// The reports, correction requests and problem reports that wait for an admin.
@Observable
final class AdminOpenCasesViewModel {
    package private(set) var reports = [AdminOpenReport]()
    private(set) var correctionRequests = [AdminCorrectionRequest]()
    package private(set) var problemReports = [AdminProblemReport]()
    /// True once a read succeeded.
    package private(set) var hasLoaded = false
    package private(set) var loadFailure: PaeoniaFailure?
    package private(set) var notice: AdminNotice?
    /// The cases a close call is running for, so a second tap does nothing.
    private var closing = Set<UUID>()

    private let gateway: any AdminGateway

    package init(gateway: any AdminGateway) {
        self.gateway = gateway
    }

    package var isEmpty: Bool { reports.isEmpty && correctionRequests.isEmpty && problemReports.isEmpty }

    package func load() async {
        do {
            async let openReports = gateway.loadOpenReports()
            async let openRequests = gateway.loadOpenCorrectionRequests()
            async let openProblems = gateway.loadOpenProblemReports()
            let result = try await (openReports, openRequests, openProblems)
            guard !Task.isCancelled else {
                return
            }
            (reports, correctionRequests, problemReports) = result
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

    /// Marks a case as handled and takes it off the list. Returns true when it went through.
    @discardableResult
    func markHandled(_ openCase: AdminOpenCase) async -> Bool {
        guard closing.insert(openCase.id).inserted else {
            return false
        }
        defer { closing.remove(openCase.id) }

        do {
            try await gateway.close(openCase)
        } catch {
            notice = AdminNotice(closeError: error)
            return false
        }
        switch openCase {
        case let .report(id): reports.removeAll { $0.id == id }
        case let .correctionRequest(id): correctionRequests.removeAll { $0.id == id }
        }
        notice = .caseHandled
        return true
    }

    package func dismissNotice() {
        notice = nil
    }
}
