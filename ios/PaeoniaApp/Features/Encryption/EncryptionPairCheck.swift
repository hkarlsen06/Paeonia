import SwiftUI

/// In Settings the latest change has already been checked by both partners.
struct EncryptionKeyChange: View {
    let change: EncryptionAccessState.Change

    private var title: LocalizedStringResource {
        switch change {
        case .own: .encryptionSettingsYourKey
        case .partner: .encryptionSettingsPartnerKey
        case .both: .encryptionSettingsBothKeys
        case .connection: .encryptionSettingsNewConnection
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
            Image(systemName: "key")
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.encryptionSettingsConfirmedChange)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("encryption.change")
    }
}

/// Checking again never sends the typed code, grants a key or changes the pairing.
struct EncryptionPairCheck: View {
    let pair: EncryptionAccessState.CheckedPair
    @State private var typed = ""
    @State private var result: Comparison?
    @State private var confirmationID = UUID()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                    Text(.encryptionVerifyMessage)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    EncryptionCodeSteps(
                        code: pair.display,
                        typed: $typed,
                        checkIdentifier: "encryption.recheck.check",
                        confirmationID: confirmationID,
                        onScan: didScan,
                        check: check
                    ) {
                        feedback
                    }
                }
                .padding(.vertical, PaeoniaSpacing.space24)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            }
            .contentMargins(for: .container, edges: .horizontal)
            .scrollDismissesKeyboard(.interactively)
            .paeoniaScreenBackground()
            .onChange(of: confirmationID) {
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                    proxy.scrollTo(confirmationID, anchor: .center)
                }
            }
        }
        .tint(.paeoniaAccentPrimary)
        .navigationTitle(Text(.encryptionSettingsCheckAgain))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onChange(of: typed) { result = nil }
        .onChange(of: pair) {
            typed = ""
            result = nil
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background { typed = "" }
        }
    }

    @ViewBuilder
    private var feedback: some View {
        if let result {
            HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
                Image(systemName: result.symbol)
                    .foregroundStyle(result.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    Text(result.title)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                    Text(result.message)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: result.feedback))
            .accessibilityIdentifier("encryption.recheck." + result.rawValue)
        }
    }

    private func didScan(_ code: String) {
        result = nil
        typed = code
        confirmationID = UUID()
    }

    private func check() {
        guard EncryptionCode.isComplete(typed) else { return }
        let comparison: Comparison
        if EncryptionCode.isSame(typed, as: pair.display) {
            comparison = .own
        } else {
            comparison = pair.matches(EncryptionCode.normalized(typed)) ? .match : .mismatch
        }
        result = comparison
        AccessibilityNotification.Announcement(comparison.feedback).post()
    }

    private enum Comparison: String {
        case own, match, mismatch

        var feedback: String {
            String(localized: title) + ". " + String(localized: message)
        }

        var title: LocalizedStringResource {
            switch self {
            case .own: .encryptionVerifyOwnCodeTitle
            case .match: .encryptionSettingsMatchTitle
            case .mismatch: .encryptionSettingsMismatchTitle
            }
        }

        var message: LocalizedStringResource {
            switch self {
            case .own: .encryptionVerifyOwnCodeMessage
            case .match: .encryptionSettingsMatch
            case .mismatch: .encryptionSettingsMismatch
            }
        }

        var symbol: String {
            switch self {
            case .own: "person.crop.circle"
            case .match: "checkmark.circle.fill"
            case .mismatch: "exclamationmark.triangle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .own: .paeoniaTextSecondary
            case .match: .paeoniaSuccess
            case .mismatch: .paeoniaWarning
            }
        }
    }
}
