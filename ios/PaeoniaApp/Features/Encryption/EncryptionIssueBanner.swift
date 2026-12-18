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

extension EncryptionAccessIssue {
    /// The source that lets a later check dismiss this banner.
    func bannerSource(needsConnection: Bool, phase: EncryptionAccessState.Phase) -> PaeoniaBannerSource? {
        switch self {
        case .wrongCode: .encryptionCode
        case .revoked: .encryptionRevoked
        case .unavailable where needsConnection || phase == .unavailable: .encryptionUnavailable
        default: nil
        }
    }
}

extension PaeoniaBannerCenter {
    /// A check that succeeded makes an earlier key failure stale. That includes a removal
    /// reported for a reply that a privacy purge dropped.
    func keysChecked(phase: EncryptionAccessState.Phase) {
        guard phase != .unavailable else { return }
        dismiss(for: .encryptionUnavailable)
        dismiss(for: .encryptionRevoked)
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
                bannerCenter?.show(
                    issue.banner,
                    for: issue.bannerSource(needsConnection: access.needsConnection, phase: access.state.phase)
                )
                access.clearIssue()
            }
    }
}
