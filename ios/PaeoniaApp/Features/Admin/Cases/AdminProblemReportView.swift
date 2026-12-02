import SwiftUI

/// One problem report: what the person wrote, their screenshots and what the app added about the
/// phone. The admin sets the status and writes a reply the person reads in the app, which also
/// sends them a push.
struct AdminProblemReportView: View {
    let report: AdminProblemReport
    let gateway: any AdminGateway
    let onChanged: @MainActor () async -> Void

    @State private var status: ProblemReportStatus
    @State private var reply: String
    @State private var screenshots: [AdminProblemReportScreenshot] = []
    @State private var isSaving = false
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dismiss) private var dismiss

    init(report: AdminProblemReport, gateway: any AdminGateway, onChanged: @escaping @MainActor () async -> Void) {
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

    var body: some View {
        List {
            Group {
                personSection
                messageSection
                if !screenshots.isEmpty {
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
        .navigationTitle(Text(.adminProblemReportTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(role: .confirm) {
                    Task { await save() }
                } label: {
                    Text(.adminProblemReportSave)
                }
                .disabled(!hasChanges || isSaving)
            }
        }
        .task {
            screenshots = (try? await gateway.loadProblemReportScreenshots(reportID: report.id)) ?? []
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
                .foregroundStyle(.paeoniaTextTertiary)
        } header: {
            Text(.adminProblemReportMessageSection)
        }
    }

    private var screenshotsSection: some View {
        Section {
            ForEach(screenshots) { screenshot in
                AsyncImage(url: screenshot.signedURL) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
                .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            }
        } header: {
            Text(.adminProblemReportScreenshotsSection)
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
                ForEach([ProblemReportStatus.investigating, .solved, .skipped], id: \.self) { option in
                    Text(option.adminTitle).tag(option)
                }
            } label: {
                Text(.adminProblemReportStatusSection)
            }
            .pickerStyle(.segmented)
            .disabled(isSaving)
        } header: {
            Text(.adminProblemReportStatusSection)
        }
    }

    private var replySection: some View {
        Section {
            PrivacySafetyMultilineField(
                text: $reply,
                label: .adminProblemReportReplySection,
                placeholder: .adminProblemReportReplyPlaceholder,
                lineLimit: 3...10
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
            if let notice = AdminNotice(problemReportError: error) { bannerCenter.show(notice.banner) }
            return
        }
        bannerCenter.show(AdminNotice.problemReportSaved.banner)
        await onChanged()
        dismiss()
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
