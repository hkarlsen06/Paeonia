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
                // First, so whom to call in an emergency is on the first screen at every text size.
                SafetyHelpCard()
                reportScope

                reportDetailsCard(
                    selectedReason: $viewModel.selectedReason,
                    note: $viewModel.note
                )
                .paeoniaMarginOffset()
                evidenceSection(selection: $viewModel.selectedEvidenceIDs)
                    .paeoniaMarginOffset()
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
                .paeoniaMarginOffset()
                .disabled(!viewModel.canSubmit)
            }
            .disabled(viewModel.isFormLocked)
            .padding(.top, PaeoniaSpacing.screenTopSpacing)
            .padding(.bottom, PaeoniaSpacing.space40)
        }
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
        // Also once it is sent. The tabs are on their way out then, and a link that waited could still
        // open the chat with the person just reported.
        .linksWait(while: viewModel.note.trimmedNonEmpty != nil)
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
            if reportTarget.hasContent {
                Text(verbatim: [
                    reportTarget.summary,
                    String(localized: evidenceConfirmation),
                    String(localized: confirmMessage),
                ].joined(separator: "\n\n"))
            } else {
                // A report about conduct takes nothing along, and the page says so.
                Text(confirmMessage)
            }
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
                ? .reportFormerIntroduction(partnerName.startingSentence)
                : .reportAndLeaveIntroduction(partnerName.startingSentence))
            // Said before the form, so nobody fills it in and then has to go back for a screenshot.
            if !isFormerPartner, !chatsAreLocked {
                Text(.reportAndLeaveChats(partnerName.startingSentence))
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
                Text(.reportAndLeaveBlockTitle(partnerName))
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.reportAndLeaveBlockDescription(partnerName))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .toggleStyle(.described)
            .tint(.paeoniaDestructive)
        }
        .paeoniaMarginOffset()
    }

    private var confirmMessage: LocalizedStringResource {
        if isFormerPartner {
            return viewModel.blockPartner
                ? .reportFormerConfirmBlockMessage(partnerName.startingSentence)
                : .reportFormerIntroduction(partnerName.startingSentence)
        }
        if viewModel.blockPartner {
            return .reportAndLeaveConfirmBlockMessage(partnerName.startingSentence)
        }
        return .reportAndLeaveConfirmMessage(partnerName.startingSentence)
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
        viewModel.selectedEvidence.items.isEmpty ? .reportEvidenceConfirmNone : .reportEvidenceConfirmSelected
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
