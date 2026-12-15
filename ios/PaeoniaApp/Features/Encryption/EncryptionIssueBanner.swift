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
                message: String(localized: .commonOfflineMessage)
            )
        }
    }
}

extension View {
    /// Shows each issue once in the shared banner, then clears it.
    func encryptionIssueBanner(_ issue: EncryptionAccessIssue?, clear: @escaping () -> Void) -> some View {
        modifier(EncryptionIssueBannerModifier(issue: issue, clear: clear))
    }
}

private struct EncryptionIssueBannerModifier: ViewModifier {
    let issue: EncryptionAccessIssue?
    let clear: () -> Void

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    func body(content: Content) -> some View {
        content
            .onChange(of: issue, initial: true) { _, issue in
                guard let issue else {
                    return
                }
                bannerCenter?.show(issue.banner)
                clear()
            }
    }
}
