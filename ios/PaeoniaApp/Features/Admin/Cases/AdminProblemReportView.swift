import SwiftUI

/// One problem report: what the person wrote, their screenshots and what the app added about the
/// phone. The admin sets the status and writes a reply the person reads in the app, which also
/// sends them a push.
struct AdminProblemReportView: View {
    package let report: AdminProblemReport
    package let gateway: any AdminGateway
    package let onChanged: @MainActor () async -> Void

    @State private var status: ProblemReportStatus
    @State private var reply: String
    @State private var screenshots: [AdminProblemReportScreenshot]?
    @State private var screenshotFailure: PaeoniaFailure?
    @State private var screenshotAttempt = 0
    @State private var isSaving = false
    @Environment(\.noticeHost) private var notices
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isReplyFocused: Bool

    package init(
        report: AdminProblemReport,
        gateway: any AdminGateway,
        onChanged: @escaping @MainActor () async -> Void
    ) {
        self.report = report
        self.gateway = gateway
        self.onChanged = onChanged
        _status = State(initialValue: report.status)
        _reply = State(initialValue: report.reply ?? "")
    }

    private var trimmedReply: String { reply.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasChanges: Bool {
        status != report.status || (!trimmedReply.isEmpty && trimmedReply != report.reply)
    }

    package var body: some View {
        List {
            Group {
                personSection
                messageSection
                if screenshots?.isEmpty == false || (screenshots == nil && report.screenshotCount > 0) {
                    screenshotsSection
                }
                diagnosticsSection
                statusSection
                replySection
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .listStyle(.insetGrouped)
        .paeoniaGroupedList()
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneBar(isFocused: isReplyFocused)
        .navigationTitle(Text(.adminProblemReportTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                PaeoniaToolbarConfirmation(.adminProblemReportSave, isLoading: isSaving) {
                    Task { await save() }
                }
                .disabled(!hasChanges)
            }
            PresenceToolbarItem()
        }
        .task(id: screenshotAttempt) {
            await loadScreenshots()
        }
    }

    private var personSection: some View {
        Section {
            NavigationLink {
                AdminUserDetailView(userID: report.userID, gateway: gateway, onChanged: onChanged)
            } label: {
                AdminUserName(name: report.userDisplayName)
            }
        }
    }

    private var messageSection: some View {
        Section {
            Text(report.message)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .textSelection(.enabled)
            Text(report.createdAt, format: .dateTime.day().month().year().hour().minute())
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextTertiary)
        } header: {
            Text(.adminProblemReportMessageSection)
        }
    }

    private var screenshotsSection: some View {
        Section {
            if let screenshots {
                ForEach(Array(screenshots.enumerated()), id: \.element.id) { index, screenshot in
                    screenshotView(screenshot, number: index + 1)
                }
            } else if let screenshotFailure {
                screenshotRetry(screenshotFailure)
            } else {
                PaeoniaLoadingState {
                    ProgressView()
                        .tint(.paeoniaAccentPrimary)
                        .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
                }
            }
        } header: {
            Text(.adminProblemReportScreenshotsSection)
        }
    }

    private func screenshotView(_ screenshot: AdminProblemReportScreenshot, number: Int) -> some View {
        AsyncImage(url: screenshot.signedURL) { phase in
            if let image = phase.image {
                image.resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: PaeoniaRadius.radius12))
                    .accessibilityLabel(Text(.problemReportScreenshotLabel(number)))
                    .privacySensitive()
            } else if let error = phase.error {
                screenshotRetry(PaeoniaFailure(error))
            } else {
                PaeoniaLoadingState {
                    Color.paeoniaBackgroundSecondary
                        .aspectRatio(screenshot.aspectRatio, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: PaeoniaRadius.radius12))
                        .overlay { ProgressView().tint(.paeoniaAccentPrimary) }
                }
            }
        }
    }

    private func screenshotRetry(_ failure: PaeoniaFailure) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(failure == .offline ? .commonLoadOfflineMessage : .commonLoadFailedMessage)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
            Button {
                // A URL may have expired. Ask for fresh ones before trying again.
                screenshots = nil
                screenshotFailure = nil
                screenshotAttempt += 1
            } label: {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }

    private func loadScreenshots() async {
        do {
            let fresh = try await gateway.loadProblemReportScreenshots(reportID: report.id)
            guard !Task.isCancelled else { return }
            screenshots = fresh
            screenshotFailure = nil
        } catch {
            guard !Task.isCancelled else { return }
            screenshotFailure = PaeoniaFailure(error)
        }
    }

    private var diagnosticsSection: some View {
        Section {
            ForEach(report.diagnostics.keys.sorted(), id: \.self) { key in
                LabeledContent {
                    Text(verbatim: report.diagnostics[key]?.description ?? "")
                        .textSelection(.enabled)
                } label: {
                    Text(verbatim: key)
                }
                .font(PaeoniaTypography.caption)
            }
        } header: {
            Text(.adminProblemReportDiagnosticsSection)
        }
    }

    private var statusSection: some View {
        Section {
            Picker(selection: $status) {
                // A new case has a current status, but cannot be moved back to it.
                if report.status == .submitted {
                    Text(.adminProblemReportStatusSubmitted)
                        .tag(ProblemReportStatus.submitted)
                        .disabled(true)
                }
                ForEach([ProblemReportStatus.investigating, .solved, .skipped], id: \.self) { option in
                    Text(option.adminTitle).tag(option)
                }
            } label: {
                Text(.adminProblemReportStatusSection)
            }
            .pickerStyle(.menu)
            .disabled(isSaving)
        }
    }

    private var replySection: some View {
        Section {
            PrivacySafetyMultilineField(
                text: $reply,
                label: .adminProblemReportReplySection,
                placeholder: .adminProblemReportReplyPlaceholder,
                lineLimit: 3...10,
                isFocused: $isReplyFocused
            )
            .disabled(isSaving)
        } header: {
            Text(.adminProblemReportReplySection)
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let newReply = !trimmedReply.isEmpty && trimmedReply != report.reply ? trimmedReply : nil
        do {
            try await gateway.updateProblemReport(
                id: report.id,
                status: status != report.status ? status : nil,
                reply: newReply
            )
        } catch {
            if let notice = AdminNotice(problemReportError: error) { notices?.show(notice.message) }
            return
        }
        notices?.show(AdminNotice.problemReportSaved.message)
        await onChanged()
        dismiss()
    }
}

private extension AdminProblemReportScreenshot {
    var aspectRatio: CGFloat {
        guard let width, let height, width > 0, height > 0 else { return 1 }
        return CGFloat(width) / CGFloat(height)
    }
}

extension ProblemReportStatus {
    /// The developer's word for a status, on the admin screens.
    var adminTitle: LocalizedStringResource {
        switch self {
        case .submitted: .adminProblemReportStatusSubmitted
        case .investigating: .adminProblemReportStatusInvestigating
        case .solved: .adminProblemReportStatusSolved
        case .skipped: .adminProblemReportStatusSkipped
        }
    }
}
