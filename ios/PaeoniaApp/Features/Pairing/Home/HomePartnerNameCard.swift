import SwiftUI

/// Offers the partner's name in notifications, which say "Your partner" until this person turns it
/// on. It shows once, after the first day. The switch stays in You, under Notifications.
struct HomePartnerNameCard: View {
    let partnerName: String
    let onTurnOn: () async -> Void
    let onNotNow: () -> Void

    var body: some View {
        PaeoniaCard {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
                    Image(systemName: "bell")
                        .foregroundStyle(.paeoniaTextSecondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                        Text(.homePartnerNameNotificationsTitle(partnerName))
                            .font(PaeoniaTypography.bodyEmphasis)
                            .foregroundStyle(.paeoniaTextPrimary)
                        Text(.homePartnerNameNotificationsMessage)
                            .font(PaeoniaTypography.body)
                            .foregroundStyle(.paeoniaTextSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                // Side by side while both labels fit on one line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PaeoniaSpacing.space8) { buttons }
                    VStack(spacing: PaeoniaSpacing.space8) { buttons }
                }
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: onNotNow) {
            Text(.homePartnerNameNotificationsNotNow)
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
        .accessibilityIdentifier("home.partnerName.notNow")
        Button {
            Task { await onTurnOn() }
        } label: {
            Text(.homePartnerNameNotificationsTurnOn)
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
        .accessibilityIdentifier("home.partnerName.turnOn")
    }
}

#if DEBUG
#Preview {
    HomePartnerNameCard(partnerName: "Robin", onTurnOn: {}, onNotNow: {})
        .padding()
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
}
#endif
