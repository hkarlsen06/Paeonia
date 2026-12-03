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
        HStack(spacing: 0) {
            PresenceCalloutContent(callout: callout, partnerName: partnerName, canOpen: callout.destination != nil) {
                openDestination()
            }
            .padding(.vertical, PaeoniaSpacing.space8)
            if isRoundInvite {
                Button(action: openDestination) {
                    Text(.callsCalloutJoin)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextInverse)
                        .padding(.horizontal, PaeoniaSpacing.space12)
                        .padding(.vertical, PaeoniaSpacing.space4)
                        .background(.paeoniaTextPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("calls.callout.join")
            }
            if let dismiss {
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
        .paeoniaGlassEffect(.regular.interactive(), in: Self.glass)
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    /// A capsule while it is one row with an icon, 52 pt tall. A message that wraps keeps that row's
    /// corners, so it matches the callouts stacked with it instead of rounding its ends into the text.
    private static var glass: RoundedRectangle {
        RoundedRectangle(cornerRadius: 26, style: .circular)
    }

    private func openDestination() {
        if let destination = callout.destination { open(destination) }
    }
}
