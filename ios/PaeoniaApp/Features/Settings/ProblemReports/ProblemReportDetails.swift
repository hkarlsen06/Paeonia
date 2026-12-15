import SwiftUI

/// The reporter can inspect every setting in the frozen snapshot before choosing Send.
struct ProblemReportDetails: View {
    let diagnostics: ProblemReportDiagnostics?

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            Text(.problemReportDiagnosticsSummary)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let diagnostics {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                        ForEach(diagnostics.details) { detail in
                            row(detail)
                        }
                    }
                } label: {
                    Text(.problemReportDiagnosticsShow)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                        .accessibilityIdentifier("problemReport.details")
                }
                .tint(.paeoniaAccentPrimary)
            } else {
                ProgressView()
                    .accessibilityLabel(Text(.commonLoading))
                    .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            }
        }
    }

    private func row(_ detail: ProblemReportDiagnostics.Detail) -> some View {
        LabeledContent {
            Text(verbatim: detail.displayValue)
                .foregroundStyle(.paeoniaTextSecondary)
        } label: {
            Text(detail.title)
                .foregroundStyle(.paeoniaTextPrimary)
        }
        .font(PaeoniaTypography.caption)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("problemReport.detail.\(detail.id.rawValue)")
    }
}
