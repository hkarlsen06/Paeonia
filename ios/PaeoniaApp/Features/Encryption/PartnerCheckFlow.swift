import SwiftUI

/// The first page explains the check and offers the two ways to do it. A scan
/// and its confirmation are the same step. Waiting never advances the bar.
struct PartnerCheckFlow<Help: View>: View {
    let comparison: PartnerComparison
    let role: PartnerCheckRole
    let guide: PartnerCheckGuide
    var reason: EncryptionCheckReason?
    var exit: OnboardingStepAction?
    var isVerifying = false
    var isBusy = false
    var hasProposal = false
    var recordMismatch: ((EncryptionAccessState.VerificationScope) -> Bool)?
    var confirm: ((PartnerConfirmation) async -> EncryptionAccessIssue?)?
    @ViewBuilder let help: Help

    @State private var journey = PartnerCheckJourney()
    @State private var scanning = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var readyToConfirm: Bool

    private var isReading: Bool { journey.reads(as: role, hasProposal: hasProposal, comparison: comparison) }
    /// Only pairing hands the reader a proposal to confirm next.
    private var waitsForPartner: Bool { isReading && !inSettings }
    private var inSettings: Bool { role == .settings }
    private var isCovered: Bool { scenePhase == .background || AppLockModel.shared.isLocked }
    private var channel: PartnerCheckChannel { comparison.guideChannel(settings: inSettings) }
    private var canFollow: Bool { !isCovered && !isSceneCaptured && scenePhase == .active }

    var body: some View {
        Group {
            switch journey.page {
            case .options: options
            case .readyToScan: readyToScan
            case .showing: showing
            case .call: call
            case .scanned, .witnessed: matched
            case .checked: checked
            case .mismatch, .expired: stopped
            }
        }
        .id(journey.page)
        .privacySensitive()
        .task(id: canFollow ? channel : nil) {
            if canFollow { await guide.watch(channel) }
        }
        .onChange(of: guide.suggestion, initial: true) { _, suggestion in
            guard canFollow, !isVerifying, let suggestion, suggestion.channel == channel else { return }
            journey.follow(suggestion.method, comparison: comparison, scanning: scanning)
        }
        .onChange(of: isCovered) { _, covered in
            // A call goes on in the Phone app. Only a QR or the camera ends here.
            if covered, journey.page != .call { leaveMethod() }
        }
        .onChange(of: journey.page) { _, page in
            // A page change removes the scanner without calling onCancel.
            if page != .options, page != .readyToScan { scanning = false }
        }
        .onChange(of: isSceneCaptured) { _, captured in
            if captured, journey.displayedQR != nil || journey.page == .witnessed { leaveMethod() }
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
            PartnerCheckMethods {
                if role != .show {
                    scanner(inPersonShape)
                }
                if showsOwnCode {
                    Button {
                        journey.show(comparison)
                        guide.choose(.show, on: channel)
                    } label: {
                        PartnerCheckMethodLabel(symbol: "qrcode", title: .encryptionPairQRShow, shape: inPersonShape)
                    }
                    .accessibilityIdentifier("encryption.pairQR.show")
                }
            } call: {
                Button(action: compareOnCall) {
                    PartnerCheckMethodLabel(symbol: "phone.fill", title: .encryptionCompareCall, shape: .wide)
                }
                .accessibilityIdentifier("encryption.verify.call")
            }
            help
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.verify.intro." + (reason?.rawValue ?? "repeat"))
    }

    private var showsOwnCode: Bool { role != .scan && !isSceneCaptured }

    /// Two ways in person stand side by side. One alone lies wide, like the call.
    private var inPersonShape: PartnerCheckMethodLabel.Shape {
        role != .show && showsOwnCode ? .tall : .wide
    }

    private func scanner(_ shape: PartnerCheckMethodLabel.Shape) -> some View {
        EncryptionPartnerScanner(
            comparison: comparison, onScan: didScan, onCompare: compareOnCall,
            onStart: {
                scanning = true
                if journey.page == .options { guide.choose(.scan, on: channel) }
            },
            onCancel: {
                scanning = false
                if journey.page == .options { guide.dismiss() }
            }
        ) {
            PartnerCheckMethodLabel(symbol: "qrcode.viewfinder", title: .encryptionPairQRScan, shape: shape)
        }
    }

    /// Showing a code on the other phone must never switch this camera on.
    private var readyToScan: some View {
        EncryptionStep(
            progress: .init(.compare, .last), symbol: "qrcode.viewfinder",
            title: .encryptionCompareScanReady, message: .encryptionPairQRScanGuide, secondary: back
        ) {
            scanner(.wide)
                .buttonStyle(.paeoniaPressableCard)
            caution
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.verify.readyToScan")
    }

    private func leaveMethod() {
        scanning = false
        guide.dismiss()
        journey.reset()
    }

    private var back: OnboardingStepAction {
        .init(title: .commonBack, isEnabled: !isVerifying, identifier: "encryption.verify.back") {
            leaveMethod()
        }
    }

    private func compareOnCall() {
        scanning = false
        guard !isCovered else { return }
        guide.choose(journey.call(as: role, hasProposal: hasProposal, comparison: comparison), on: channel)
    }

    private func didScan(_ payload: String) {
        scanning = false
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
            primary: waitsForPartner ? nil : action(.encryptionCompareMatch, for: comparison.compared),
            primaryContext: callMessage, secondary: back
        ) {
            PartnerSafetyCode(code: comparison.safetyCode)
                .accessibilityFocused($readyToConfirm)
            if waitsForPartner {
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
        Button {
            // Always stop, even when the record fails and shows its own error.
            if !inSettings { _ = recordMismatch?(comparison.scope) }
            guide.dismiss()
            journey.reset(to: .mismatch)
        } label: {
            Text(.encryptionCompareDifferent)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .paeoniaTapTarget()
        }
        .buttonStyle(.plain)
        .disabled(isBusy || isVerifying)
        .accessibilityIdentifier("encryption.verify.different")
    }
}

private extension PartnerCheckFlow {
    var matched: some View {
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

    func action(_ title: LocalizedStringResource, for approval: PartnerConfirmation?) -> OnboardingStepAction {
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

    var checked: some View {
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

    var stopped: some View {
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
