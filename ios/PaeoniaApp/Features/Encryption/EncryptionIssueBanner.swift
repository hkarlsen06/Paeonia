import SwiftUI

extension EncryptionAccessIssue {
    var cloudSaveMessage: LocalizedStringResource {
        switch self {
        case .offline: .commonOfflineMessage
        case .cloudUnavailable: .encryptionRotationRetry
        case .cloudUnconfirmed: .encryptionRotationUnconfirmed
        default: .commonActionFailedMessage
        }
    }

    var banner: PaeoniaBannerContent {
        switch self {
        case .signOutIncomplete:
            .error(
                title: String(localized: .encryptionIssueSignOutTitle),
                message: String(localized: .encryptionIssueSignOutMessage),
                timing: .untilDismissed
            )
        case .unavailable:
            .error(message: String(localized: .commonActionFailedMessage))
        case .wrongCode:
            .error(
                title: String(localized: .encryptionIssueWrongCodeTitle),
                message: String(localized: .encryptionIssueWrongCodeMessage)
            )
        case .expired:
            .error(
                title: String(localized: .encryptionIssueExpiredTitle),
                message: String(localized: .encryptionIssueExpiredMessage)
            )
        case .revoked:
            .error(
                title: String(localized: .encryptionIssueRevokedTitle),
                message: String(localized: .encryptionIssueRevokedMessage),
                timing: .untilDismissed
            )
        case .cloudUnavailable, .cloudUnconfirmed:
            .error(
                title: String(localized: .encryptionIssueCloudTitle),
                message: String(
                    localized: self == .cloudUnconfirmed ? .encryptionRotationUnconfirmed : .encryptionIssueCloudMessage
                ),
                timing: .untilDismissed
            )
        case .offline:
            .error(
                title: String(localized: .commonOfflineTitle),
                message: String(localized: .commonOfflineMessage),
                timing: .untilOnline
            )
        }
    }
}

extension View {
    /// Shows each issue once in the shared banner, then clears it.
    func encryptionIssueBanner(_ access: EncryptionAccess) -> some View {
        modifier(EncryptionIssueBannerModifier(access: access))
    }
}

private struct EncryptionIssueBannerModifier: ViewModifier {
    let access: EncryptionAccess

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    func body(content: Content) -> some View {
        content
            .onChange(of: access.issue, initial: true) { _, issue in
                guard let issue else { return }
                let source: PaeoniaBannerSource? = switch issue {
                case .wrongCode: .encryptionCode
                case .unavailable where access.needsConnection || access.state.phase == .unavailable:
                    .encryptionUnavailable
                default: nil
                }
                bannerCenter?.show(issue.banner, for: source)
                access.clearIssue()
            }
    }
}
