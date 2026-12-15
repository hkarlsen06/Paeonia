import SwiftUI

/// Count only screens where someone has a decision to make. Waiting for
/// Keychain, a connection or another person has no measurable completion.
struct EncryptionProgress: View {
    enum TaskName {
        case setup, recovery, compare, approval, devices

        var label: LocalizedStringResource {
            switch self {
            case .setup: .encryptionProgressSetup
            case .recovery: .encryptionProgressRecovery
            case .compare: .encryptionProgressCompare
            case .approval: .encryptionProgressApproval
            case .devices: .encryptionProgressDevices
            }
        }
    }

    enum Step: Int, CaseIterable { case first = 1, last }

    @AccessibilityFocusState(for: .voiceOver) private var announcesStep: Bool
    let task: TaskName
    let step: Step

    init(_ task: TaskName, _ step: Step) {
        self.task = task
        self.step = step
    }

    var position: LocalizedStringResource {
        .mailComposerStep(step.rawValue, Step.allCases.count)
    }

    var body: some View {
        let count = Step.allCases.count
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            EncryptionRowContent {
                Text(task.label)
            } accessory: {
                Text(position)
            }
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)

            OnboardingProgressTrack(fraction: Double(step.rawValue) / Double(count))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(task.label))
        .accessibilityValue(Text(position))
        .accessibilityIdentifier("encryption.progress")
        .accessibilityFocused($announcesStep)
        .accessibilityDefaultFocus($announcesStep, true)
        .task(id: step) {
            if task == .devices, step == .last {
                guard await EncryptionConfirmationFocus.isReady() else { return }
            }
            announcesStep = true
        }
    }
}

/// Dismissing the system alert can move VoiceOver to a help button at the old
/// alert's position. Let the alert and the new screen settle before moving
/// focus once. Leaving the screen cancels the request, never the user's action.
@MainActor
enum EncryptionConfirmationFocus {
    static func isReady() async -> Bool {
        guard UIAccessibility.isVoiceOverRunning else { return false }
        try? await Task.sleep(for: .seconds(PaeoniaMotion.motionSlow + PaeoniaMotion.motionFast))
        return !Task.isCancelled && UIAccessibility.isVoiceOverRunning
    }
}
