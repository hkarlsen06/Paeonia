import SwiftUI

struct EncryptionSetupStep: View {
    let model: EncryptionScreenModel
    let signOut: OnboardingStepAction

    @State private var showsKey = false

    var body: some View {
        if showsKey {
            key
        } else {
            introduction
        }
    }

    private var introduction: some View {
        EncryptionStep(
            progress: .init(.setup, .first),
            art: AnyView(EncryptionSealingArt()),
            title: .encryptionSetupTitle,
            message: .encryptionSetupMessage,
            primary: OnboardingStepAction(
                title: .encryptionSetupNext, isEnabled: !model.isWorking, identifier: "encryption.setup.next"
            ) { showsKey = true },
            secondary: signOut
        ) {
            EncryptionPrivacyButton()
        }
    }

    private var key: some View {
        EncryptionStep(
            progress: .init(.setup, .last),
            art: AnyView(EncryptionKeyArt()),
            title: .encryptionSetupKeyTitle,
            primary: OnboardingStepAction(
                title: .encryptionSetupButton, isLoading: model.activity == .settingUp,
                isEnabled: !model.isWorking, identifier: "encryption.setup.create"
            ) { model.run(.create) },
            secondary: OnboardingStepAction(
                title: .commonBack, isEnabled: !model.isWorking, identifier: "encryption.setup.back"
            ) { showsKey = false }
        ) {
            EncryptionFacts {
                EncryptionFact(symbol: "icloud", text: .encryptionSetupFactCloud)
                EncryptionFact(symbol: "exclamationmark.lock", text: .encryptionSetupFactNoSpare)
            }
        }
    }
}

/// This device asked for access and shows the code the approving phone types.
struct EncryptionRequestStep: View {
    let model: EncryptionScreenModel
    let code: String
    let expires: Date
    let scope: RecoveryScope
    let signOut: OnboardingStepAction

    private var isPersonal: Bool { scope == .personal }

    var body: some View {
        // The first scheduled date can be in the future. It tells SwiftUI
        // when to refresh, not whether the request has already expired.
        TimelineView(.explicit([expires])) { _ in
            if Date.now >= expires {
                expired
            } else {
                waiting
            }
        }
    }

    private var waiting: some View {
        EncryptionStep(
            progress: scope == .history ? nil : .init(.recovery, .last),
            symbol: isPersonal ? "lock.iphone" : "person.2.fill",
            title: isPersonal ? .encryptionRequestPersonalTitle : .encryptionRequestReleasedTitle,
            message: isPersonal ? .encryptionRequestPersonalMessage : .encryptionRequestReleasedMessage,
            secondary: OnboardingStepAction(
                title: .encryptionRequestCancelButton,
                isEnabled: !model.isWorking,
                identifier: "encryption.request.cancelOwn"
            ) {
                model.run(.cancelRequest)
            }
        ) {
            EncryptionCodeDisplay(label: .encryptionRequestCodeLabel, code: code)
            EncryptionFact(
                symbol: "clock",
                text: .encryptionRequestExpires(expires.formatted(date: .omitted, time: .shortened))
            )
            EncryptionDisclosure(title: .encryptionRequestWhereTitle, identifier: "encryption.request.where") {
                Text(.encryptionRequestWhereDetail)
                    .accessibilityIdentifier("encryption.request.where.detail")
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Resolve the previous request first. A successful approval can lose its
    /// reply, and only a fresh directory read can tell us where to go next.
    private var expired: some View {
        EncryptionStep(
            symbol: "clock",
            tone: .attention,
            title: .encryptionRequestExpired,
            message: .encryptionRequestExpiredDetail,
            primary: OnboardingStepAction(
                title: .encryptionWaitingCheckButton,
                isLoading: model.activity == .refreshing, isEnabled: !model.isWorking,
                identifier: "encryption.request.refresh"
            ) { model.run(.refresh) },
            primaryContext: .encryptionRequestExpired,
            secondary: signOut
        ) { EmptyView() }
    }
}

/// This person is set up, and the partner has not turned encryption on yet.
struct EncryptionWaitingStep: View {
    let model: EncryptionScreenModel
    let signOut: OnboardingStepAction

    var body: some View {
        EncryptionStep(
            symbol: "hourglass",
            title: .encryptionWaitingTitle,
            message: .encryptionWaitingMessage,
            primary: OnboardingStepAction(
                title: .encryptionWaitingCheckButton,
                isLoading: model.activity == .refreshing, isEnabled: !model.isWorking,
                identifier: "encryption.waiting.refresh"
            ) {
                model.run(.refresh)
            },
            primaryContext: .encryptionWaitingMessage,
            secondary: signOut,
            inlineActions: model.deferredSaveDevice != nil
        ) {
            EncryptionRequestCards(model: model)
            EncryptionDeferredKeyButton(model: model)
        }
    }
}

/// The check can have started on another device. Wait for the person here
/// to ask for the code before displaying it.
/// A short set of choices on one surface, one row each, like a settings group.
struct EncryptionChoiceGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .background(.paeoniaSurfacePrimary)
        .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
        .buttonStyle(EncryptionRowButtonStyle())
    }
}

/// One choice: what it is and what it gives back.
struct EncryptionChoiceRow: View {
    let title: LocalizedStringResource
    let detail: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            EncryptionRowLabel(title, detail: detail, accessory: .chevron)
        }
    }
}
