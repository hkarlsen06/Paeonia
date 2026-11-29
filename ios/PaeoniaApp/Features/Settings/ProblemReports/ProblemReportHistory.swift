import SwiftUI

/// The reports this person sent, newest first, each with its status and the developer's reply.
struct ProblemReportHistory: View {
    let reports: [ProblemReport]?
    let loadFailure: PaeoniaFailure?
    /// Reports whose reply was new on this visit. They keep the attention tile until the screen closes.
    let newReplyIDs: Set<UUID>

    var body: some View {
        if let reports, !reports.isEmpty {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                Text(.problemReportHistoryHeader)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)

                ForEach(reports) { report in
                    ProblemReportCard(report: report, isReplyNew: newReplyIDs.contains(report.id))
                }
            }
        } else if reports == nil, let loadFailure {
            Text(loadFailure == .offline ? .commonLoadOfflineMessage : .problemReportHistoryLoadFailed)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }
}

private struct ProblemReportCard: View {
    let report: ProblemReport
    let isReplyNew: Bool

    var body: some View {
        PaeoniaCard(surface: isReplyNew ? .attention : .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(report.status.title)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(report.status.isOpen ? .paeoniaTextSecondary : .paeoniaAccentPrimary)
                    Spacer(minLength: PaeoniaSpacing.space8)
                    Text(report.createdAt, format: .dateTime.day().month().year())
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextTertiary)
                }

                Text(report.message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(6)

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
