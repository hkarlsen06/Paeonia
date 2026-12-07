import SwiftUI
import UIKit

/// The reports, correction requests and problem reports nobody has handled yet, the one that has
/// waited longest first. A report or request row opens the person it is about, where an admin can
/// ban them, and a swipe or a long press marks it as handled. A problem report row opens the
/// report, where the admin sets its status and replies.
struct AdminOpenCasesView: View {
    private let gateway: any AdminGateway
    @State private var viewModel: AdminOpenCasesViewModel
    /// The case the admin asked to mark as handled, while the confirmation is up.
    @State private var caseToClose: AdminOpenCase?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    @MainActor
    init(gateway: any AdminGateway) {
        self.gateway = gateway
        _viewModel = State(initialValue: AdminOpenCasesViewModel(gateway: gateway))
    }

    var body: some View {
        List {
            Group {
                if !viewModel.reports.isEmpty {
                    reportsSection
                }
                if !viewModel.correctionRequests.isEmpty {
                    correctionRequestsSection
                }
                if !viewModel.problemReports.isEmpty {
                    problemReportsSection
                }
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .listStyle(.insetGrouped)
        .paeoniaGroupedList()
        .overlay { overlay }
        .navigationTitle(Text(.adminHubOpenCases))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.load()
        }
        .refreshable {
            await viewModel.load()
        }
        .onChange(of: viewModel.notice) { _, notice in
            guard let notice else {
                return
            }
            bannerCenter.show(notice.banner)
            viewModel.dismissNotice()
        }
        .alert(
            Text(.adminCasesMarkHandledConfirmTitle),
            isPresented: Binding(get: { caseToClose != nil }, set: { if !$0 { caseToClose = nil } }),
            presenting: caseToClose
        ) { openCase in
            Button {
                Task { await viewModel.markHandled(openCase) }
            } label: {
                Text(.adminCasesMarkHandled)
            }

            Button(role: .cancel, action: {}) {
                Text(.commonCancel)
            }
        } message: { _ in
            Text(.adminCasesMarkHandledConfirmMessage)
        }
    }

    private var reportsSection: some View {
        Section {
            ForEach(viewModel.reports) { report in
                NavigationLink {
                    userDetail(report.reportedUserID)
                } label: {
                    AdminOpenReportRow(report: report)
                }
                .swipeActions(edge: .trailing) {
                    markHandledButton(.report(report.id))
                }
                .contextMenu {
                    markHandledButton(.report(report.id))
                    // The moderation commands take the report's id.
                    Button {
                        UIPasteboard.general.string = report.id.uuidString.lowercased()
                    } label: {
                        Label {
                            Text(.adminCasesCopyReportID)
                        } icon: {
                            Image(systemName: "doc.on.doc")
                        }
                    }
                }
            }
        } header: {
            Text(.adminCasesReportsSection)
        }
    }

    private var correctionRequestsSection: some View {
        Section {
            ForEach(viewModel.correctionRequests) { request in
                NavigationLink {
                    userDetail(request.userID)
                } label: {
                    AdminCorrectionRequestRow(request: request)
                }
                .swipeActions(edge: .trailing) {
                    markHandledButton(.correctionRequest(request.id))
                }
                .contextMenu {
                    markHandledButton(.correctionRequest(request.id))
                }
            }
        } header: {
            Text(.adminCasesCorrectionsSection)
        }
    }

    private var problemReportsSection: some View {
        Section {
            ForEach(viewModel.problemReports) { report in
                NavigationLink {
                    AdminProblemReportView(
                        report: report,
                        gateway: gateway,
                        onChanged: { [viewModel] in await viewModel.load() }
                    )
                } label: {
                    AdminProblemReportRow(report: report)
                }
            }
        } header: {
            Text(.adminCasesProblemReportsSection)
        }
    }

    /// Asks first, because a closed case does not come back to this list.
    private func markHandledButton(_ openCase: AdminOpenCase) -> some View {
        Button {
            caseToClose = openCase
        } label: {
            Label {
                Text(.adminCasesMarkHandled)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
        }
        .tint(.paeoniaAccentPrimary)
    }

    private func userDetail(_ userID: UUID) -> some View {
        AdminUserDetailView(
            userID: userID,
            gateway: gateway,
            onChanged: { [viewModel] in await viewModel.load() }
        )
    }

    @ViewBuilder
    private var overlay: some View {
        if !viewModel.hasLoaded, let failure = viewModel.loadFailure {
            PaeoniaLoadFailureView(failure: failure, offlineMessage: .commonLoadOfflineMessage) {
                Button {
                    Task { await viewModel.load() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
            }
            .padding(.vertical, PaeoniaSpacing.space20)
            .contentMargins(for: .container, edges: .horizontal)
        } else if !viewModel.hasLoaded {
            ProgressView()
        } else if viewModel.isEmpty {
            PaeoniaEmptyStateView(
                title: .adminCasesEmptyTitle,
                message: .adminCasesEmptyMessage,
                systemImage: "checkmark.bubble"
            )
        }
    }
}
