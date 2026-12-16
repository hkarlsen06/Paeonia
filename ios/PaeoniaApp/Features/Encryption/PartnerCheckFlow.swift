import SwiftUI

/// The first page explains the check and offers the two ways to do it. A scan
/// and its confirmation are the same step. Waiting never advances the bar.
struct PartnerCheckFlow<Help: View>: View {
    let comparison: PartnerComparison
    let role: PartnerCheckRole
    var reason: EncryptionCheckReason?
    var exit: OnboardingStepAction?
    var isVerifying = false
    var isBusy = false
    var hasProposal = false
    var confirm: ((PartnerConfirmation) async -> EncryptionAccessIssue?)?
    @ViewBuilder let help: Help

    @State private var journey = PartnerCheckJourney()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var readyToConfirm: Bool

    private var isReading: Bool {
        if hasProposal || comparison.canRedisplayProposal { return false }
        return role == .show || (role == .reconnect && !comparison.scope.scansByDefault)
    }
    private var inSettings: Bool { role == .settings }
    private var isCovered: Bool { scenePhase == .background || AppLockModel.shared.isLocked }

    var body: some View {
        Group {
            switch journey.page {
            case .options: options
            case .showing: showing
            case .call: call
            case .scanned, .witnessed: matched
            case .checked: checked
            case .mismatch, .expired: stopped
            }
        }
        .id(journey.page)
        .privacySensitive()
        .onChange(of: isCovered) { _, covered in
            if covered { journey.reset() }
        }
        .onChange(of: isSceneCaptured) { _, captured in
            if captured, journey.displayedQR != nil || journey.page == .witnessed { journey.reset() }
        }
        .onChange(of: comparison) { old, new in
            let wasReading = journey.page == .call
            journey.updated(from: old, to: new)
            if wasReading, journey.page == .call, hasProposal { readyToConfirm = true }
        }
        .task(id: journey.deadline) {
            guard let deadline = journey.deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled, deadline == journey.deadline else { return }
            journey.reset(to: .expired)
        }
    }

    private var options: some View {
        EncryptionStep(
            progress: .init(.compare, .first), illustration: .pairedPhones,
            title: reason?.copy.title ?? .encryptionCompareRecheck,
            message: reason?.copy.message ?? .encryptionCompareRecheckDetail,
            secondary: exit
        ) {
            EncryptionChoiceGroup {
                if role != .show {
                    scanner
                    divider
                }
                if role != .scan, !isSceneCaptured {
                    Button { journey.show(comparison) } label: {
                        EncryptionRowLabel(.encryptionPairQRShow, symbol: "qrcode", accessory: .chevron)
                    }
                    .accessibilityIdentifier("encryption.pairQR.show")
                    divider
                }
                Button(action: compareOnCall) {
                    EncryptionRowLabel(.encryptionCompareCall, symbol: "phone", accessory: .chevron)
                }
                .accessibilityIdentifier("encryption.verify.call")
            }
            help
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.verify.intro." + (reason?.rawValue ?? "repeat"))
    }

    private var divider: some View { Divider().padding(.leading, PaeoniaSpacing.space16) }

    private var scanner: some View {
        EncryptionPartnerScanner(comparison: comparison, onScan: didScan, onCompare: compareOnCall) {
            EncryptionRowLabel(.encryptionPairQRScan, symbol: "qrcode.viewfinder", accessory: .chevron)
        }
    }

    private var back: OnboardingStepAction {
        .init(title: .commonBack, isEnabled: !isVerifying, identifier: "encryption.verify.back") {
            journey.reset()
        }
    }

    private func compareOnCall() {
        guard !isCovered else { return }
        journey.reset(to: .call)
    }

    private func didScan(_ payload: String) {
        guard !isCovered, !isSceneCaptured else { return }
        journey.scanned(payload, in: comparison)
    }

    private var showing: some View {
        EncryptionStep(
            progress: .init(.compare, .last),
            title: .encryptionCompareShowTitle, message: showMessage,
            primary: inSettings ? OnboardingStepAction(title: .commonDone, identifier: "encryption.recheck.done") {
                dismiss()
            } : nil,
            secondary: back
        ) {
            if let payload = journey.displayedQR {
                PartnerQRDisplay(payload: payload)
            }
            caution
        }
    }

    private var showMessage: LocalizedStringResource {
        if inSettings { return .encryptionCompareShowSettings }
        if comparison.canRedisplayProposal { return .encryptionCompareShowAgain }
        return .encryptionCompareShowMessage
    }

    private var call: some View {
        EncryptionStep(
            progress: .init(.compare, .last), symbol: "phone.fill",
            title: isReading ? .encryptionCompareReadTitle : .encryptionCompareListenTitle,
            message: callMessage,
            primary: isReading ? nil : action(.encryptionCompareMatch, for: comparison.compared),
            primaryContext: callMessage, secondary: back
        ) {
            PartnerSafetyCode(code: comparison.safetyCode)
                .accessibilityFocused($readyToConfirm)
            if isReading {
                Text(.encryptionCompareReading)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("encryption.verify.reading")
            }
            caution
            different
        }
    }

    private var callMessage: LocalizedStringResource {
        if isReading { return .encryptionCompareReadMessage }
        return hasProposal ? .encryptionCompareFinishMessage : .encryptionCompareListenMessage
    }

    @ViewBuilder
    private var caution: some View {
        if reason?.needsExplanation == true {
            Text(.encryptionSettingsConfirmChange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("encryption.change")
        }
    }

    private var different: some View {
        Button { journey.reset(to: .mismatch) } label: {
            Text(.encryptionCompareDifferent)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .paeoniaTapTarget()
        }
        .buttonStyle(.plain)
        .disabled(isVerifying)
        .accessibilityIdentifier("encryption.verify.different")
    }

    private var matched: some View {
        let looking = journey.page == .witnessed
        let message: LocalizedStringResource = looking ? .encryptionCompareWitnessMessage : .encryptionCompareScanned
        return EncryptionStep(
            progress: .init(.compare, .last),
            symbol: looking ? "iphone.gen3" : "checkmark", tone: looking ? .neutral : .checked,
            title: looking ? .encryptionCompareWitnessTitle : .encryptionSettingsMatchTitle,
            message: message,
            primary: action(looking ? .encryptionCompareWitnessButton : .encryptionCompareConfirm,
                            for: journey.confirmation),
            primaryContext: message, secondary: back
        ) {
            caution
            if looking { different }
        }
    }

    private func action(_ title: LocalizedStringResource, for approval: PartnerConfirmation?) -> OnboardingStepAction {
        .init(
            title: title, isLoading: isVerifying, isEnabled: !isBusy && approval != nil,
            identifier: inSettings ? "encryption.recheck.check" : "encryption.verify.check"
        ) {
            guard let approval, !isBusy, !isCovered else { return }
            if inSettings {
                journey.reset(to: .checked)
            } else if let confirm {
                Task {
                    if await confirm(approval) == .wrongCode { journey.reset(to: .mismatch) }
                }
            }
        }
    }

    private var checked: some View {
        EncryptionStep(
            progress: .init(.compare, .last), symbol: "checkmark", tone: .checked,
            title: .encryptionSettingsMatchTitle, message: .encryptionSettingsMatch,
            primary: OnboardingStepAction(title: .commonDone) { dismiss() }
        ) {
            EncryptionCheckHelp()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.recheck.match")
    }

    private var stopped: some View {
        let expired = journey.page == .expired
        return EncryptionStep(
            progress: .init(.compare, .last), symbol: expired ? "clock" : "pause.fill",
            title: expired ? .encryptionCompareExpired : .encryptionSettingsMismatchTitle,
            message: expired ? .encryptionCompareQrInvalid :
                (inSettings ? .encryptionSettingsMismatch : .encryptionCompareStopped),
            secondary: back
        ) { EmptyView() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(expired ? "encryption.verify.expired" : "encryption.recheck.mismatch")
    }
}
