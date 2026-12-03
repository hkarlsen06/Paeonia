import SwiftUI

/// What the partner just did, in glass on the call while it covers the partner's avatar,
/// as the avatar would say it. A tap opens it. What the partner opened from Together stays until it
/// is opened or closed, so it has a ✕ at the trailing end (`dismiss`), and an invite to a
/// live round has Join before it.
struct CallCallout: View {
    let callout: PresenceCallout
    let partnerName: String
    let open: (PresenceDestination) -> Void
    var dismiss: (() -> Void)?

    private var isRoundInvite: Bool {
        if case let .together(notice) = callout, case .round = notice.together { true } else { false }
    }

    var body: some View {
        CallNoticeRow(cornerRadius: 26, hasActions: isRoundInvite || dismiss != nil) {
            PresenceCalloutContent(callout: callout, partnerName: partnerName, canOpen: callout.destination != nil) {
                openDestination()
            }
            .padding(.vertical, PaeoniaSpacing.space8)
        } actions: {
            if isRoundInvite {
                CallNoticeButton(title: .callsCalloutJoin, action: openDestination)
                    .accessibilityIdentifier("calls.callout.join")
            }
            if let dismiss {
                CallNoticeDismiss(label: .appBannerDismissButton, action: dismiss)
                    .accessibilityIdentifier("calls.callout.dismiss")
            }
        }
    }

    private func openDestination() {
        if let destination = callout.destination { open(destination) }
    }
}
