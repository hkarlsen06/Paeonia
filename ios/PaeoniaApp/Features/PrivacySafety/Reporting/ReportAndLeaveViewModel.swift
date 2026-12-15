import Foundation
import Observation

@Observable
final class ReportAndLeaveViewModel {
    enum Notice: Equatable {
        case reasonRequired
        case submitFailed(PaeoniaFailure)
        /// The content changed after the preview. The preview loads again with nothing turned on.
        case evidenceChanged
    }

    /// What the reporter can choose to share from the reported content.
    enum EvidenceState: Equatable {
        case loading
        case loaded(ReportEvidence)
        case failed
    }

    private let service: (any PrivacySafetyServicing)?
    private let operationProvider: any SyncClientOperationProviding
    private var pendingSubmission: PrivacyReportSubmission?
    private var evidenceLoadID: UUID?

    var selectedReason: PrivacyReportReason?
    var note = ""
    /// Blocking is deliberately opt-in. Never infer it from opening this flow or
    /// from the reason the user selects.
    var blockPartner = false
    /// Nothing is shared until the reporter turns it on, one part at a time.
    var selectedEvidenceIDs = Set<String>()
    private(set) var evidenceState = EvidenceState.loading

    private(set) var isSubmitting = false
    /// True once the report went through. The relationship has ended by then, so
    /// the form stays locked and a second report cannot be filed.
    private(set) var didSubmit = false
    private(set) var notice: Notice?

    var isFormLocked: Bool {
        isSubmitting || didSubmit
    }

    var canSubmit: Bool {
        selectedReason != nil && !isFormLocked
    }

    init(
        service: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault(),
        operationProvider: (any SyncClientOperationProviding)? = nil
    ) {
        self.service = service
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
    }

    /// The parts the reporter turned on, exactly as the preview shows them.
    var selectedEvidence: ReportEvidence {
        guard case let .loaded(evidence) = evidenceState else { return .none }
        return evidence.selecting(selectedEvidenceIDs)
    }

    func loadEvidence(target: PrivacyReportTarget) async {
        guard !isFormLocked else { return }
        await refreshEvidence(target: target)
    }

    private func refreshEvidence(target: PrivacyReportTarget) async {
        let load = UUID()
        evidenceLoadID = load
        // A reloaded field can have the same id and different content. The reporter must choose it again.
        selectedEvidenceIDs = []
        pendingSubmission = nil
        guard let service else {
            evidenceState = .failed
            return
        }
        evidenceState = .loading
        do {
            let evidence = try await service.loadReportEvidence(target: target)
            try Task.checkCancellation()
            guard evidenceLoadID == load, !didSubmit else { return }
            evidenceState = .loaded(evidence)
        } catch is CancellationError {
            return
        } catch {
            guard evidenceLoadID == load, !didSubmit else { return }
            selectedEvidenceIDs = []
            evidenceState = .failed
        }
    }

    func prepareConfirmation() -> Bool {
        guard !isFormLocked else {
            return false
        }
        guard selectedReason != nil else {
            notice = .reasonRequired
            return false
        }
        return true
    }

    @discardableResult
    func submit(target: PrivacyReportTarget) async -> Bool {
        guard !isFormLocked else {
            return false
        }
        guard let service else {
            notice = .submitFailed(.other)
            return false
        }
        guard let selectedReason else {
            notice = .reasonRequired
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        let submission = preparedSubmission(
            target: target,
            reason: selectedReason
        )

        do {
            _ = try await service.submitReportAndLeave(submission)
            pendingSubmission = nil
            selectedEvidenceIDs = []
            evidenceState = .loaded(.none)
            didSubmit = true
            return true
        } catch is CancellationError {
            return false
        } catch let PaeoniaConvexError.server(code, _) where code == Self.evidenceChangedCode {
            await reloadChangedEvidence(target: target)
            return false
        } catch {
            notice = .submitFailed(PaeoniaFailure(error))
            return false
        }
    }

    func dismissNotice() {
        notice = nil
    }

    private func reloadChangedEvidence(target: PrivacyReportTarget) async {
        notice = .evidenceChanged
        // Keep the form locked until the replacement preview is ready.
        await refreshEvidence(target: target)
    }

    /// What the backend answers when the reported content changed since the preview.
    static let evidenceChangedCode = "40001"

    private func preparedSubmission(
        target: PrivacyReportTarget,
        reason: PrivacyReportReason
    ) -> PrivacyReportSubmission {
        let draft = PrivacyReportSubmission.Draft(
            target: target, reason: reason, note: note, blockPartner: blockPartner, evidence: selectedEvidence
        )
        if let pendingSubmission, pendingSubmission.draft == draft { return pendingSubmission }
        let submission = PrivacyReportSubmission(draft: draft, operation: operationProvider.makeOperation())
        pendingSubmission = submission
        return submission
    }
}
