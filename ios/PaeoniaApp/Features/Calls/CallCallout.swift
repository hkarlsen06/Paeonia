import SwiftUI

/// What the partner just did, in a glass capsule on the call while it covers the partner's avatar,
/// as the avatar would say it. A tap opens it. A lasting callout stays until it is opened or closed,
/// and the capsule's trailing end closes it.
struct CallCallout: View {
    let callout: PresenceCallout
    let partnerName: String
    let open: (PresenceDestination) -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            PresenceCalloutContent(callout: callout, partnerName: partnerName, canOpen: callout.destination != nil) {
                if let destination = callout.destination { open(destination) }
            }
            .padding(.vertical, PaeoniaSpacing.space8)
            if callout.lasts {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.paeoniaTextSecondary)
                        .frame(width: 44)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(.appBannerDismissButton))
                .accessibilityIdentifier("calls.callout.dismiss")
            }
        }
        .fixedSize()
        .glassEffect(.regular.interactive(), in: Capsule())
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }
}
