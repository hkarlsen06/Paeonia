import SwiftUI

/// One data request type: what it does, the latest request's status and date, and
/// the button that sends a new request.
struct PrivacyRequestRow: View {
    let kind: PrivacyRequestKind
    let latestRequest: PrivacyRequest?
    /// True until the first load settles, so "nothing sent yet" is not shown for
    /// requests that have not arrived.
    let isLoading: Bool
    let isSubmitting: Bool
    let onRequest: () -> Void

    private var isActive: Bool {
        latestRequest?.isActive == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(kind.title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)

                Text(kind.description)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            statusArea

            Button(action: onRequest) {
                Text(isActive ? .privacySafetyRequestActive : kind.actionTitle)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: isSubmitting))
            .disabled(isLoading || isSubmitting || isActive)
            .accessibilityLabel(Text(buttonTitle))
        }
        .padding(PaeoniaSpacing.space16)
    }

    @ViewBuilder
    private var statusArea: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text(.privacySafetyLoading))
        } else if let latestRequest {
            status(latestRequest)
        }
    }

    private func status(_ request: PrivacyRequest) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            RequestStatusLine(date: request.requestedAt) {
                Label {
                    Text(request.status.title)
                } icon: {
                    Image(systemName: statusIcon(request.status))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(statusColor(request.status))
            }

            if let message = request.visibleStatusMessage?.nilIfBlank {
                Text(verbatim: message)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var buttonTitle: LocalizedStringResource {
        if isSubmitting {
            return .privacySafetyRequestSending
        }
        if isActive {
            return .privacySafetyRequestActive
        }
        return kind.actionTitle
    }

    private func statusIcon(_ status: PrivacyRequestStatus) -> String {
        switch status {
        case .submitted, .verifying, .processing:
            "clock"
        case .completed:
            "checkmark.circle"
        case .rejected, .cancelled:
            "xmark.circle"
        }
    }

    private func statusColor(_ status: PrivacyRequestStatus) -> Color {
        switch status {
        case .submitted, .verifying, .processing:
            .paeoniaAccentPrimary
        case .completed:
            .paeoniaSuccess
        case .rejected, .cancelled:
            .paeoniaTextTertiary
        }
    }
}

/// A request or support case, with its date below the status if they do not fit on one line.
struct RequestStatusLine<Status: View>: View {
    let date: Date
    @ViewBuilder let status: Status

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                status.fixedSize()
                Spacer(minLength: PaeoniaSpacing.space8)
                timestamp.fixedSize()
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                status
                timestamp
            }
        }
        .font(PaeoniaTypography.caption)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timestamp: some View {
        Text(date, format: .dateTime.day().month().year())
            .monospacedDigit()
            .foregroundStyle(.paeoniaTextSecondary)
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
