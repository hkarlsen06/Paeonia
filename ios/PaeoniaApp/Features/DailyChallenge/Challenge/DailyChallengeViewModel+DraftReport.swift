import Foundation

extension DailyChallengeViewModel {
    /// Whether this phone has unsent work on today's question.
    struct DraftReport: Equatable {
        let instanceID: UUID
        let hasDraft: Bool
    }

    /// Whether this phone holds something for a question that a skip would throw away:
    /// a draft, a voice answer recording now, or an answer still sending.
    func hasUnsentWork(for questionID: UUID) -> Bool {
        hasDraftContent(for: questionID) || recordingQuestionID == questionID || isSending(questionID)
    }

    /// A skip swaps the question for both partners, so it waits while either of them
    /// has unsent work on it.
    func isSkipBlocked(_ question: DailyChallengeQuestion) -> Bool {
        question.partnerHasDraft || hasUnsentWork(for: question.id)
    }

    func setRecording(_ isRecording: Bool, for questionID: UUID) {
        if isRecording {
            recordingQuestionID = questionID
        } else if recordingQuestionID == questionID {
            recordingQuestionID = nil
        }
    }

    /// What the server should know about today's question, or nil when there is none.
    var draftReport: DraftReport? {
        guard let today = snapshot.todayQuestion else { return nil }
        return DraftReport(instanceID: today.id, hasDraft: hasUnsentWork(for: today.id))
    }

    /// Tells the server each time `draftReport` changes, so the partner's Skip turns
    /// off while this person writes, records or sends. Ends with the signed-in user.
    func observeDraftReports() {
        let reports = Observations<DraftReport?, Never>.untilFinished { [weak self] in
            guard let self else { return .finish }
            return .next(self.draftReport)
        }
        draftReportObservation = Task { [weak self] in
            for await report in reports {
                self?.scheduleDraftReport(report)
            }
        }
    }

    /// Stops reporting when the signed-in user changes. What the server heard was
    /// about the user who left.
    func stopDraftReports() {
        draftReportObservation?.cancel()
        draftReportObservation = nil
        draftReportTimer?.cancel()
        draftReportTimer = nil
        scheduledDraftReport = nil
        reportedDraft = nil
    }

    /// Forgets what the server heard and tells it again. A load calls this, so a
    /// report lost on the way, or one from before a relaunch, is put right.
    func reportDraftAgain() {
        reportedDraft = nil
        scheduleDraftReport(draftReport)
    }

    /// Sends unsent work at once, so the partner can't skip in the gap. Clearing it
    /// waits out `draftReportDelay`, so deleting a letter and typing again sends nothing.
    private func scheduleDraftReport(_ report: DraftReport?) {
        guard report != scheduledDraftReport else { return }
        draftReportTimer?.cancel()
        draftReportTimer = nil
        scheduledDraftReport = nil
        guard let report, report != reportedDraft else { return }
        if report.hasDraft {
            sendDraftReport(report)
            return
        }
        scheduledDraftReport = report
        draftReportTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.draftReportDelay)
            guard !Task.isCancelled, let self else { return }
            self.scheduledDraftReport = nil
            self.draftReportTimer = nil
            self.sendDraftReport(report)
        }
    }

    /// Sends in a task of its own, so a newer report can't cancel one already on its way.
    private func sendDraftReport(_ report: DraftReport) {
        reportedDraft = report
        let service = self.service
        Task { [weak self] in
            do {
                try await service.reportDraft(instanceID: report.instanceID, hasDraft: report.hasDraft)
            } catch {
                // The server refuses a question the partner just skipped. Trying again
                // would fail the same way, so the next change or load sends it instead.
                guard let self else { return }
                if self.reportedDraft == report { self.reportedDraft = nil }
                if !error.isCancellation {
                    self.logFailure("Reporting unsent work on today's question failed", error)
                }
            }
        }
    }
}
