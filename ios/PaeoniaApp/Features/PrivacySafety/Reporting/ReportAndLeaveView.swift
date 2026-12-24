import SwiftUI

struct ReportAndLeaveView: View {
    let partnerName: String
    let onReportedAndLeft: () -> Void

    private let reportTarget: PrivacyReportTarget
    private let isFormerPartner: Bool
    /// The paywall opens this page too, where the person can't open a chat to save anything from it.
    private let chatsAreLocked: Bool
    private let onClose: (() -> Void)?

    @State private var viewModel: ReportAndLeaveViewModel
    @State private var isConfirmingSubmission = false
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    @FocusState private var isNoteFocused: Bool

    init(
        partnerUserID: UUID,
        partnerName: String,
        reportTarget: PrivacyReportTarget? = nil,
        isFormerPartner: Bool = false,
        chatsAreLocked: Bool = false,
        onClose: (() -> Void)? = nil,
        service: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault(),
        operationProvider: (any SyncClientOperationProviding)? = nil,
        onReportedAndLeft: @escaping () -> Void = {}
    ) {
        self.partnerName = partnerName
        self.isFormerPartner = isFormerPartner
        self.chatsAreLocked = chatsAreLocked
        self.onClose = onClose
        self.reportTarget = reportTarget ?? .conduct(userID: partnerUserID)
        self.onReportedAndLeft = onReportedAndLeft
        _viewModel = State(
            initialValue: ReportAndLeaveViewModel(
                service: service,
                operationProvider: operationProvider
            )
        )
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        PaeoniaReadableScroll(alignment: .leading) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                reportScope

                reportDetailsCard(
                    selectedReason: $viewModel.selectedReason,
                    note: $viewModel.note
                )
                evidenceSection(selection: $viewModel.selectedEvidenceIDs)
                blockCard(blockPartner: $viewModel.blockPartner)

                Button {
                    if viewModel.prepareConfirmation() {
                        isConfirmingSubmission = true
                    }
                } label: {
                    Label {
                        Text(isFormerPartner ? .reportFormerSubmit : .reportAndLeaveSubmitButton(partnerName))
                    } icon: {
                        Image(systemName: isFormerPartner ? "flag.fill" : "heart.slash.fill")
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(PaeoniaDestructiveButtonStyle(isLoading: viewModel.isSubmitting))
                .disabled(!viewModel.canSubmit)
            }
            .disabled(viewModel.isFormLocked)
            .padding(.top, PaeoniaSpacing.screenTopSpacing)
            .padding(.bottom, PaeoniaSpacing.space40)
        }
        // A reason that may need emergency help adds a line to the card. Animating the whole
        // page moves the card's edge and everything below it with that line.
        .animation(
            reduceMotion ? nil : PaeoniaMotion.stateChange,
            value: viewModel.selectedReason?.suggestsEmergencyHelp == true
        )
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneBar(isFocused: isNoteFocused)
        .paeoniaScreenBackground()
        .navigationTitle(Text(isFormerPartner ? .reportFormerTitle : .reportAndLeaveTitle))
        .toolbar {
            if let onClose {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose(action: onClose)
                        .disabled(viewModel.isSubmitting)
                }
            }
        }
        .interactiveDismissDisabled(viewModel.isSubmitting)
        .task {
            if reportTarget.hasContent, viewModel.evidenceState == .loading {
                await viewModel.loadEvidence(target: reportTarget)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // Going back mid-send would leave the app unaware that the relationship
        // ended. This also turns off the swipe-back gesture.
        .navigationBarBackButtonHidden(viewModel.isSubmitting)
        .onChange(of: viewModel.notice) { _, notice in
            guard let notice else {
                return
            }
            showBanner(for: notice)
            viewModel.dismissNotice()
        }
        .alert(
            Text(isFormerPartner ? .reportFormerConfirmTitle(partnerName) : .reportAndLeaveConfirmTitle(partnerName)),
            isPresented: $isConfirmingSubmission
        ) {
            Button(role: .destructive) {
                submit()
            } label: {
                Text(isFormerPartner ? .reportFormerSubmit : .reportAndLeaveConfirmAction)
            }

            Button(role: .cancel, action: {}) {
                Text(.commonCancel)
            }
        } message: {
            Text(verbatim: [
                reportTarget.summary,
                String(localized: evidenceConfirmation),
                String(localized: confirmMessage),
            ].joined(separator: "\n\n"))
        }
    }

    private var reportScope: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(reportTarget.summary)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
            if !reportTarget.hasContent {
                Text(.reportEvidenceConduct)
            }
            Text(isFormerPartner
                ? .reportFormerIntroduction(partnerName)
                : .reportAndLeaveIntroduction(partnerName))
            // Said before the form, so nobody fills it in and then has to go back for a screenshot.
            if !isFormerPartner {
                Text(chatsAreLocked ? .reportAndLeaveChatsLocked : .reportAndLeaveChats)
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func reportDetailsCard(
        selectedReason: Binding<PrivacyReportReason?>,
        note: Binding<String>
    ) -> some View {
        PaeoniaCard(surface: .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                ReportReasonField(selection: selectedReason)

                Divider()
                    .overlay(.paeoniaBorder)

                reportNoteField(note: note)
            }
        }
    }

    private func reportNoteField(note: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.reportAndLeaveNoteLabel)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityHidden(true)

            Text(.reportAndLeaveNoteDescription)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            PrivacySafetyMultilineField(
                text: note,
                label: .reportAndLeaveNoteLabel,
                placeholder: .reportAndLeaveNotePlaceholder,
                isFocused: $isNoteFocused
            )
        }
    }

    private func blockCard(blockPartner: Binding<Bool>) -> some View {
        PaeoniaCard(surface: .raised) {
            Toggle(isOn: blockPartner) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(.reportAndLeaveBlockTitle(partnerName))
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)

                    Text(.reportAndLeaveBlockDescription(partnerName))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(.paeoniaDestructive)
        }
    }

    private var confirmMessage: LocalizedStringResource {
        if isFormerPartner {
            return viewModel.blockPartner
                ? .reportFormerConfirmBlockMessage(partnerName)
                : .reportFormerIntroduction(partnerName)
        }
        if viewModel.blockPartner {
            return .reportAndLeaveConfirmBlockMessage(partnerName)
        }
        return .reportAndLeaveConfirmMessage(partnerName)
    }

    /// Reports success from the same task that sent the report, so the app still
    /// learns that the relationship ended if this screen is gone by then. The task
    /// takes its own copies of everything it uses for that reason.
    private func submit() {
        let viewModel = self.viewModel
        let target = reportTarget
        let bannerCenter = self.bannerCenter
        let onReportedAndLeft = self.onReportedAndLeft
        let successMessage: LocalizedStringResource = isFormerPartner
            ? .reportFormerSubmitted
            : .reportAndLeaveSubmittedMessage

        Task {
            guard await viewModel.submit(target: target) else {
                return
            }
            bannerCenter.show(
                .info(
                    title: String(localized: .reportAndLeaveSubmittedTitle),
                    message: String(localized: successMessage)
                )
            )
            onReportedAndLeft()
        }
    }

    private func showBanner(for notice: ReportAndLeaveViewModel.Notice) {
        switch notice {
        case .reasonRequired:
            bannerCenter.show(
                .error(
                    message: String(localized: .reportAndLeaveReasonRequiredTitle)
                )
            )
        case .evidenceChanged:
            bannerCenter.show(.error(message: String(localized: .reportEvidenceChanged)))
        case let .submitFailed(failure):
            // Only a phone without a connection is told to check it.
            bannerCenter.show(
                .error(
                    title: String(localized: .reportAndLeaveFailedTitle),
                    message: String(
                        localized: failure == .offline
                            ? .reportAndLeaveFailedMessage
                            : .commonActionFailedMessage
                    ),
                    timing: failure == .offline
                        ? .offlineThen(String(localized: .commonActionFailedMessage))
                        : .untilDismissed
                )
            )
        }
    }
}

extension ReportAndLeaveView {
    @ViewBuilder
    func evidenceSection(selection: Binding<Set<String>>) -> some View {
        if reportTarget.hasContent {
            ReportEvidenceSection(
                partnerName: partnerName,
                target: reportTarget,
                state: viewModel.evidenceState,
                selection: selection,
                onRetry: loadEvidence
            )
        }
    }

    /// Says exactly what leaves the phone besides the report itself.
    var evidenceConfirmation: LocalizedStringResource {
        if !reportTarget.hasContent { return .reportEvidenceConduct }
        return viewModel.selectedEvidence.items.isEmpty ? .reportEvidenceConfirmNone : .reportEvidenceConfirmSelected
    }

    func loadEvidence() {
        let viewModel = self.viewModel
        let target = reportTarget
        Task { await viewModel.loadEvidence(target: target) }
    }
}

#Preview {
    NavigationStack {
        ReportAndLeaveView(
            partnerUserID: UUID(),
            partnerName: "Oda",
            service: nil
        )
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
