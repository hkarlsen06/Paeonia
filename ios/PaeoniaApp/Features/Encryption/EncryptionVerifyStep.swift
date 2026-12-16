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

extension EnvironmentValues {
    /// Presentation only. Both phones still check the keys and the signed proposal.
    @Entry var encryptionAcceptedInvite: Bool?
}

/// The same two decisions are available after a typed invite and after a key change.
/// Only the phone that still needs to check scans an already confirmed partner.
struct EncryptionVerifyStep: View {
    let model: EncryptionScreenModel
    let comparison: PartnerComparison
    let signOut: OnboardingStepAction
    let guide: PartnerCheckGuide

    @Environment(\.encryptionAcceptedInvite) private var joined
    private var reason: EncryptionCheckReason { .init(model) }

    private var role: PartnerCheckRole {
        .suggested(for: model.state, comparison: comparison, joined: joined)
    }

    var body: some View {
        PartnerCheckFlow(
            comparison: comparison, role: role, guide: guide, reason: reason, exit: signOut,
            isVerifying: model.activity == .verifying, isBusy: model.isWorking,
            hasProposal: model.state.needsOnlyTheirCode, recordMismatch: model.recordMismatch
        ) { confirmation in
            await model.perform(.confirmPartner(confirmation))
        } help: {
            if reason.needsExplanation {
                EncryptionDisclosure(title: .encryptionVerifyWhyChanged, identifier: "encryption.verify.whyChanged") {
                    Text(.encryptionVerifyWhyChangedDetail)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .accessibilityIdentifier("encryption.verify.whyChanged.detail")
                }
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
}
