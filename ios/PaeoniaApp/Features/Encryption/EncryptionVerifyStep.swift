import SwiftUI

/// A device can name a sign-out it just completed. A changed code on its
/// own says nothing about which action the other person took.
enum EncryptionCheckReason: String {
    case paired, signedOut, startedOver, own, partner, both, connection

    init(_ model: EncryptionScreenModel) {
        switch model.state.change {
        case .partner: self = .partner
        case .both: self = .both
        case .connection: self = .connection
        case .own, nil:
            let current = model.state.devices.first(where: \.current)?.id
            switch model.deviceChange {
            case .signedOutOthers(let device) where current == device:
                self = .signedOut
            case .startedOver(let device) where current == device:
                self = .startedOver
            default:
                self = model.state.change == .own ? .own : .paired
            }
        }
    }

    var copy: (title: LocalizedStringResource, message: LocalizedStringResource) {
        switch self {
        case .paired: (.encryptionVerifyIntroPairedTitle, .encryptionVerifyIntroPairedMessage)
        case .signedOut: (.encryptionVerifyIntroSignedOutTitle, .encryptionVerifyIntroSignedOutMessage)
        case .startedOver: (.encryptionVerifyIntroStartedOverTitle, .encryptionVerifyIntroSignedOutMessage)
        case .own: (.encryptionVerifyIntroOwnTitle, .encryptionVerifyIntroOwnMessage)
        case .partner: (.encryptionVerifyIntroPartnerTitle, .encryptionVerifyIntroPartnerMessage)
        case .both: (.encryptionVerifyIntroBothTitle, .encryptionVerifyIntroBothMessage)
        case .connection: (.encryptionVerifyIntroConnectionTitle, .encryptionVerifyIntroConnectionMessage)
        }
    }

    var needsExplanation: Bool { self == .own || self == .partner || self == .both }
}

/// First explain the pause. Either partner can show a code first, and
/// switching back to show it doesn't discard a partially entered code.
struct EncryptionVerifyStep: View {
    let model: EncryptionScreenModel
    let code: String
    let signOut: OnboardingStepAction

    private enum Page { case introduction, choose, check }
    @State private var page = Page.introduction
    @State private var showsMine = false
    @State private var typed = ""
    @State private var confirmationID = UUID()
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    private var reason: EncryptionCheckReason { .init(model) }

    var body: some View {
        Group {
            switch page {
            case .introduction: introduction
            case .choose: choices
            case .check: partnerCode
            }
        }
        .id(page)
    }

    private var introduction: some View {
        let copy = reason.copy
        return EncryptionStep(
            progress: model.state.needsOnlyTheirCode ? .init(.compare, .first) : nil,
            symbol: "person.2.fill",
            title: copy.title,
            message: copy.message,
            primary: OnboardingStepAction(title: .encryptionVerifyNext, identifier: "encryption.verify.continue") {
                page = model.state.needsOnlyTheirCode ? .check : .choose
            },
            secondary: signOut
        ) {
            if reason.needsExplanation {
                EncryptionDisclosure(title: .encryptionVerifyWhyChanged, identifier: "encryption.verify.whyChanged") {
                    Text(.encryptionVerifyWhyChangedDetail)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .accessibilityIdentifier("encryption.verify.whyChanged.detail")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.verify.intro.\(reason.rawValue)")
    }

    private var choices: some View {
        EncryptionStep(
            progress: .init(.compare, .first),
            symbol: "person.2.fill",
            title: .encryptionVerifyTitle,
            message: .encryptionVerifyShare,
            secondary: OnboardingStepAction(title: .commonBack, identifier: "encryption.verify.reason") {
                showsMine = false
                page = .introduction
            },
            inlineActions: true
        ) {
            EncryptionChoiceGroup {
                EncryptionShowCode(code: code, identifier: "encryption.verify.show", expanded: $showsMine)
                Divider().padding(.leading, PaeoniaSpacing.space16)
                Button { page = .check } label: {
                    EncryptionRowLabel(.encryptionVerifyCheckTheirs, symbol: "qrcode.viewfinder", accessory: .chevron)
                }
                .accessibilityIdentifier("encryption.verify.next")
            }
            EncryptionDisclosure(title: .encryptionVerifyLater, identifier: "encryption.verify.later") {
                Text(.encryptionVerifyLaterDetail)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .accessibilityIdentifier("encryption.verify.later.detail")
                EncryptionDeferredKeyButton(model: model)
            }
            if let offer = model.state.earlierKey {
                EncryptionEarlierKeyView(offer: offer, model: model)
            }
            EncryptionRequestCards(model: model)
        }
    }

    private var partnerCode: some View {
        EncryptionStep(
            progress: .init(.compare, .last),
            symbol: "person.2.fill",
            title: .encryptionVerifyEnter,
            message: .encryptionVerifyMessage,
            secondary: OnboardingStepAction(
                title: .commonBack, isEnabled: !model.isWorking, identifier: "encryption.verify.back"
            ) { page = model.state.needsOnlyTheirCode ? .introduction : .choose },
            inlineActions: true,
            scrollTarget: confirmationID
        ) {
            if reason.needsExplanation {
                Text(.encryptionSettingsConfirmChange)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityIdentifier("encryption.change")
            }
            EncryptionCodeSteps(
                code: code,
                typed: $typed,
                isChecking: model.activity == .verifying,
                isBusy: model.isWorking,
                showsOwnCode: false,
                checkIdentifier: "encryption.verify.check",
                confirmationID: confirmationID,
                onScan: { scanned in
                    typed = scanned
                    confirmationID = UUID()
                },
                check: check
            ) {
                EmptyView()
            }
        }
    }

    private func check() {
        guard !model.isWorking, EncryptionCode.isComplete(typed) else {
            return
        }
        // Typing the code this phone shows would compare a key with itself.
        if EncryptionCode.isSame(typed, as: code) {
            bannerCenter?.show(
                .error(
                    title: String(localized: .encryptionVerifyOwnCodeTitle),
                    message: String(localized: .encryptionVerifyOwnCodeMessage)
                ),
                for: .encryptionCode
            )
            return
        }
        model.run(.verify(code: EncryptionCode.normalized(typed)))
    }
}

/// No code is shown automatically, including when a pending check resumes.
struct EncryptionShowCode: View {
    let code: String
    let identifier: String
    @Binding var expanded: Bool

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 0) {
                EncryptionRowLabel(
                    expanded ? .encryptionVerifyHideMine : .encryptionVerifyShowMine, symbol: "qrcode"
                )
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .padding(.trailing, PaeoniaSpacing.space16)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(Text(expanded ? .gamesConversationResultExpanded : .gamesConversationResultCollapsed))
        .accessibilityIdentifier(identifier)
        if expanded {
            EncryptionOwnCode(code: code)
        }
    }
}
