import SwiftUI

/// The reports this person sent, newest first, each with its status and the developer's reply.
struct ProblemReportHistory: View {
    let reports: [ProblemReport]?
    let loadFailure: PaeoniaFailure?
    /// Reports whose reply was new on this visit. They keep the attention tile until the screen closes.
    let newReplyIDs: Set<UUID>
    let isLoading: Bool
    let onRetry: () -> Void

    var body: some View {
        if let reports, !reports.isEmpty {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                Text(.problemReportHistoryHeader)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)

                ForEach(reports) { report in
                    ProblemReportCard(report: report, isReplyNew: newReplyIDs.contains(report.id))
                        .paeoniaMarginOffset()
                }
            }
        } else if reports == nil, let loadFailure {
            VStack(spacing: PaeoniaSpacing.space8) {
                Text(loadFailure == .offline ? .commonLoadOfflineMessage : .problemReportHistoryLoadFailed)
                    .font(PaeoniaTypography.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.paeoniaTextSecondary)
                Button(action: onRetry) { Text(.commonTryAgain) }
                    .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isLoading))
                    .disabled(isLoading)
            }
            .frame(maxWidth: .infinity)
        } else if reports == nil, isLoading {
            PaeoniaLoadingState {
                ProgressView().tint(.paeoniaAccentPrimary)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct ProblemReportCard: View {
    let report: ProblemReport
    let isReplyNew: Bool

    var body: some View {
        PaeoniaCard(surface: isReplyNew ? .attention : .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                RequestStatusLine(date: report.createdAt) {
                    Text(report.status.title)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(report.status.isOpen ? .paeoniaTextSecondary : .paeoniaSuccess)
                }

                Text(report.message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if let reply = report.reply {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                        Text(.problemReportReplyLabel)
                            .font(PaeoniaTypography.caption.weight(.semibold))
                            .foregroundStyle(.paeoniaTextSecondary)
                        Text(reply)
                            .font(PaeoniaTypography.body)
                            .foregroundStyle(.paeoniaTextPrimary)
                    }
                    .padding(.top, PaeoniaSpacing.space4)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

extension ProblemReportStatus {
    var title: LocalizedStringResource {
        switch self {
        case .submitted: .problemReportStatusSubmitted
        case .investigating: .problemReportStatusInvestigating
        case .solved: .problemReportStatusSolved
        case .skipped: .problemReportStatusSkipped
        }
    }

    /// Still waits for the developer.
    var isOpen: Bool { self == .submitted || self == .investigating }
}
