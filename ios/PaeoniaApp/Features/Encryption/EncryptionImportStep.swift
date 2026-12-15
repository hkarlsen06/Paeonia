import SwiftUI

/// Only an approved, unlocked phone can run this step. The user can pause
/// between transactions. Previously verified copies are never sent back.
struct EncryptionImportStep: View {
    let access: EncryptionAccess
    @State private var confirmingLater = false

    var body: some View {
        PaeoniaScreenFrame {
            EncryptionStep(
                symbol: "clock.arrow.circlepath",
                tone: access.incompleteImport ? .attention : .neutral,
                title: .encryptionEarlierTitle,
                message: access.incompleteImport ? .encryptionEarlierPartial : .encryptionEarlierMessage,
                primary: primary,
                secondary: secondary
            ) {
                if let progress = access.importProgress {
                    ProgressView {
                        Text(progress.processingFiles ? .encryptionEarlierFiles : .encryptionEarlierRunning)
                            .font(PaeoniaTypography.body)
                            .foregroundStyle(.paeoniaTextSecondary)
                    }
                    .tint(.paeoniaAccentPrimary)
                    .accessibilityIdentifier("encryption.earlier.progress")
                }
                EncryptionFacts {
                    if access.activeIdentity?.coupleID != nil {
                        EncryptionFact(symbol: "person.2", text: .encryptionEarlierPartner)
                    }
                    EncryptionFact(symbol: "externaldrive", text: .encryptionEarlierLimits)
                    EncryptionFact(symbol: "questionmark.bubble", text: .encryptionEarlierAuthorship)
                }
            }
        }
        .alert(Text(.encryptionEarlierLater), isPresented: $confirmingLater) {
            Button { access.deferImport() } label: { Text(.encryptionEarlierLater) }
            Button(role: .cancel) {} label: { Text(.commonCancel) }
        } message: {
            Text(.encryptionEarlierLaterWarning)
        }
        .accessibilityIdentifier("encryption.earlier")
    }

    private var primary: OnboardingStepAction {
        if access.importProgress != nil {
            return OnboardingStepAction(title: .encryptionEarlierPause, identifier: "encryption.earlier.pause") {
                access.pauseImport()
            }
        }
        return OnboardingStepAction(
            title: access.state.earlierContent == .active ? .encryptionEarlierResume : .encryptionEarlierButton,
            isEnabled: !access.isWorking,
            identifier: "encryption.earlier.start"
        ) {
            access.startImport()
        }
    }

    private var secondary: OnboardingStepAction? {
        guard access.importProgress == nil else { return nil }
        return OnboardingStepAction(
            title: .encryptionEarlierLater,
            isEnabled: !access.isWorking,
            identifier: "encryption.earlier.later"
        ) {
            confirmingLater = true
        }
    }
}
