import SwiftUI

/// The sheet covers the app's root banner, so it mounts the shared banner itself.
/// `PrivacySafetyView` still turns the view model's notices into banners. A failed
/// send keeps the typed text and leaves the sheet open. Cancel and a swipe down keep
/// the text too.
struct PrivacyCorrectionRequestView: View {
    @Bindable var viewModel: PrivacySafetyViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    private var isSubmitting: Bool {
        viewModel.isSubmitting(.correction)
    }
    @FocusState private var isDetailsFocused: Bool

    var body: some View {
        NavigationStack {
            correctionContent
        }
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.large])
        .presentationBackground(.paeoniaBackgroundPrimary)
        .interactiveDismissDisabled(isSubmitting)
    }

    private var correctionContent: some View {
        ScrollView {
            formContent
        }
        .scrollBounceBehavior(.basedOnSize)
        .paeoniaScreenBackground()
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneBar(isFocused: isDetailsFocused)
        .paeoniaBottomBar {
            submitButton
        }
        .navigationTitle(Text(.privacySafetyCorrectionFormTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Text(.commonCancel)
                }
                .disabled(isSubmitting)
                .accessibilityIdentifier("privacy.correction.cancel")
                .tint(.paeoniaTextPrimary)
            }
        }
    }

    private var formContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            detailsField
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.screenTopSpacing)
        .padding(.bottom, PaeoniaSpacing.space24)
        .paeoniaReadableWidth(alignment: .leading)
    }

    private var detailsField: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.privacySafetyCorrectionDetailsLabel)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityHidden(true)

            PrivacySafetyMultilineField(
                text: $viewModel.correctionDraft,
                label: .privacySafetyCorrectionDetailsLabel,
                placeholder: .privacySafetyCorrectionDetailsPlaceholder,
                lineLimit: 4...9,
                focusesOnAppear: true,
                isFocused: $isDetailsFocused
            )
            .accessibilityIdentifier("privacy.correction.details")
            .disabled(isSubmitting)
        }
    }

    private var submitButton: some View {
        Button {
            Task {
                if await viewModel.submitRequest(
                    kind: .correction,
                    requesterNote: viewModel.correctionDraft
                ) {
                    viewModel.correctionDraft = ""
                    dismiss()
                }
            }
        } label: {
            Text(.privacySafetyCorrectionSubmit)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSubmitting))
        .disabled(!viewModel.canSubmitCorrection(details: viewModel.correctionDraft))
        .accessibilityLabel(Text(submitButtonTitle))
        .accessibilityIdentifier("privacy.correction.submit")
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space12)
        .paeoniaReadableWidth()
        .onboardingBottomBarFade()
    }

    private var submitButtonTitle: LocalizedStringResource {
        isSubmitting ? .privacySafetyRequestSending : .privacySafetyCorrectionSubmit
    }
}
