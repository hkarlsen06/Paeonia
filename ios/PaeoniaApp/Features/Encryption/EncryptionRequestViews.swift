import SwiftUI

/// Use the same description in the list and above the approval code field.
private extension EncryptionAccessState.Request {
    var title: LocalizedStringResource {
        switch scope {
        case .personal: .encryptionRequestRowPersonal
        case .released: .encryptionRequestRowReleased
        case .history: .encryptionHistoryRow
        }
    }
}

struct EncryptionRequestLabel: View {
    let request: EncryptionAccessState.Request

    var body: some View {
        EncryptionRowLabel(
            title: Text(request.title),
            detail: Text(.encryptionRequestRowExpires(request.expires.formatted(.clock()))),
            accessory: .chevron,
            titleColor: .paeoniaAccentPrimary
        )
    }
}

/// The waiting requests on a full-screen step, one group that opens the check.
struct EncryptionRequestCards: View {
    let model: EncryptionScreenModel

    @State private var opened: EncryptionAccessState.Request?

    var body: some View {
        if !model.state.requests.isEmpty {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                Text(.encryptionRequestsHeader)
                    .paeoniaEyebrowStyle()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .paeoniaLabelInset(over: PaeoniaRadius.radius20)
                EncryptionChoiceGroup {
                    ForEach(model.state.requests) { request in
                        if request.id != model.state.requests.first?.id {
                            Divider()
                                .padding(.leading, PaeoniaSpacing.space16)
                        }
                        Button {
                            opened = request
                        } label: {
                            EncryptionRequestLabel(request: request)
                        }
                        .accessibilityIdentifier("encryption.request.open")
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .encryptionApprovalSheet(for: $opened, model: model)
        }
    }
}

/// The waiting requests as rows of the settings groups. The screen itself presents
/// the check, because a sheet on a section would attach to each of its rows.
struct EncryptionRequestRows: View {
    let model: EncryptionScreenModel
    @Binding var opened: EncryptionAccessState.Request?

    var body: some View {
        if !model.state.requests.isEmpty {
            Section {
                ForEach(model.state.requests) { request in
                    Button {
                        opened = request
                    } label: {
                        EncryptionRequestLabel(request: request)
                    }
                    .accessibilityIdentifier("encryption.request.open")
                }
            } header: {
                Text(.encryptionRequestsHeader)
            }
        }
    }
}

extension View {
    /// Opens the check for a request, and closes it once the request is no longer
    /// waiting, because it was approved, declined or ran out.
    func encryptionApprovalSheet(
        for opened: Binding<EncryptionAccessState.Request?>,
        model: EncryptionScreenModel
    ) -> some View {
        modifier(EncryptionApprovalPresenter(opened: opened, model: model))
    }
}

private struct EncryptionApprovalPresenter: ViewModifier {
    @Binding var opened: EncryptionAccessState.Request?
    let model: EncryptionScreenModel

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    func body(content: Content) -> some View {
        content
            .sheet(item: $opened) { request in
                sheet(for: request)
            }
            .onChange(of: model.state.requests) { _, requests in
                if let opened, !requests.contains(opened) {
                    self.opened = nil
                }
            }
    }

    @ViewBuilder
    private func sheet(for request: EncryptionAccessState.Request) -> some View {
        let approval = EncryptionApprovalSheet(request: request, model: model) { opened = nil }
            .presentationBackground(.paeoniaBackgroundPrimary)
        if let bannerCenter {
            approval.paeoniaBanner(bannerCenter)
        } else {
            approval
        }
    }
}

/// Review who asked and what they would get before entering the approval code.
struct EncryptionApprovalSheet: View {
    let request: EncryptionAccessState.Request
    let model: EncryptionScreenModel
    let onClose: () -> Void

    @State private var enteringCode = false
    @State private var code = ""

    private var isPersonal: Bool { request.scope == .personal }

    private var reviewTitle: LocalizedStringResource {
        switch request.scope {
        case .personal: .encryptionApprovePersonalTitle
        case .released: .encryptionApproveReleasedTitle
        case .history: .encryptionHistoryRow
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if enteringCode {
                    entry
                } else {
                    review
                }
            }
            .id(enteringCode)
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .padding(.bottom, PaeoniaSpacing.space16)
            .paeoniaScreenBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onClose) {
                        Text(.commonCancel)
                    }
                    .tint(.paeoniaTextPrimary)
                    .accessibilityIdentifier("encryption.request.cancel")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityIdentifier("encryption.request.sheet")
    }

    private var review: some View {
        EncryptionStep(
            progress: .init(.approval, .first),
            symbol: isPersonal ? "lock.iphone" : "person.2.fill",
            tone: .attention,
            title: reviewTitle,
            message: isPersonal ? .encryptionApprovePersonalMessage : .encryptionApproveReleasedMessage,
            primary: OnboardingStepAction(
                title: .encryptionApproveEnter, isEnabled: !model.isWorking && !model.needsConnection,
                identifier: "encryption.request.next"
            ) { enteringCode = true },
            secondary: OnboardingStepAction(
                title: .encryptionApproveDeclineButton, isEnabled: !model.isWorking,
                identifier: "encryption.request.decline"
            ) { model.run(.decline(request: request.id)) }
        ) {
            approvalFacts
            expiry
        }
    }

    private var entry: some View {
        EncryptionStep(
            progress: .init(.approval, .last),
            symbol: isPersonal ? "lock.iphone" : "person.2.fill",
            title: .encryptionApproveEnter,
            primary: OnboardingStepAction(
                title: .encryptionApproveButton, isLoading: model.activity == .approving,
                isEnabled: !model.isWorking && !model.needsConnection && EncryptionCode.isComplete(code),
                identifier: "encryption.request.approve", action: approve
            ),
            secondary: OnboardingStepAction(
                title: .commonBack, isEnabled: !model.isWorking, identifier: "encryption.request.back"
            ) { enteringCode = false },
            inlineActions: true
        ) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                EncryptionCodeField(
                    label: isPersonal ? .encryptionApprovePersonalCodeField : .encryptionApproveReleasedCodeField,
                    code: $code
                )
                expiry
                    .paeoniaLabelInset(over: PaeoniaRadius.radius16)
            }
        }
    }

    private var expiry: some View {
        Text(.encryptionApproveExpires(request.expires.formatted(.clock())))
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("encryption.request.codeExpiry")
    }

    private var approvalFacts: some View {
        EncryptionFacts {
            switch request.scope {
            case .personal:
                EncryptionFact(symbol: "iphone", text: .encryptionApprovePersonalFact)
            case .released:
                EncryptionFact(symbol: "arrow.uturn.backward", text: .encryptionHistoryFactShared)
                EncryptionFact(symbol: "person.2", text: .encryptionApproveReleasedFactCodes)
            case .history:
                EncryptionFact(symbol: "arrow.uturn.backward", text: .encryptionHistoryFactShared)
                EncryptionFact(symbol: "key", text: .encryptionHistoryFactKey)
                    .accessibilityIdentifier("encryption.request.history.key")
            }
        }
    }

    private func approve() {
        guard !model.isWorking, !model.needsConnection, EncryptionCode.isComplete(code) else {
            return
        }
        model.run(.approve(request: request.id, code: EncryptionCode.normalized(code)))
    }
}

#if DEBUG
#Preview("Approve partner") {
    EncryptionApprovalSheet(
        request: .init(id: UUID(), scope: .released, expires: .now.addingTimeInterval(600)),
        model: EncryptionScreenModel(state: EncryptionAccessState()),
        onClose: {}
    )
    .preferredColorScheme(.dark)
}
#endif
