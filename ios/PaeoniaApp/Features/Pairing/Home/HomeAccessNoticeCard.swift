import StoreKit
import SwiftUI

/// The Home notice about the subscription (`AccessNotice`). It stays until the payment goes through,
/// renewal is back on, the reminder's days are over, or this person swipes it away. The person who pays
/// gets a button to Apple's subscription page, the same sheet Settings opens.
struct HomeAccessNoticeCard: View {
    let notice: AccessNotice

    @State private var isManagingSubscription = false
    /// The narrowest the text gets beside the button before the button moves under it.
    @ScaledMetric(relativeTo: .body) private var textWidthBesideButton: CGFloat = 280

    var body: some View {
        PaeoniaCard {
            // A wide card, as on an iPad, has room for the button beside the text, and a
            // phone puts it under the text at full width.
            ViewThatFits(in: .horizontal) {
                if let buttonTitle {
                    HStack(spacing: PaeoniaSpacing.space12) {
                        text
                            .frame(idealWidth: textWidthBesideButton)
                        manageButton(buttonTitle)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    text
                    if let buttonTitle {
                        manageButton(buttonTitle)
                    }
                }
            }
        }
        .manageSubscriptionsSheet(isPresented: $isManagingSubscription)
    }

    private func manageButton(_ title: LocalizedStringResource) -> some View {
        Button {
            isManagingSubscription = true
        } label: {
            Text(title)
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
    }

    private var text: some View {
        HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
            Image(systemName: systemImage)
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                if let message {
                    Text(message)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var systemImage: String {
        switch notice {
        case .paymentProblem: "creditcard"
        case .ending: "calendar"
        case .running: "arrow.triangle.2.circlepath"
        }
    }

    private var title: LocalizedStringResource {
        switch notice {
        case .paymentProblem:
            .homeAccessNoticePaymentTitle
        case let .ending(endsAt, _):
            .homeAccessNoticeEndingTitle(endsAt.formatted(.dateTime.day().month(.abbreviated)))
        case .running:
            .homeAccessNoticeRunningTitle
        }
    }

    private var message: LocalizedStringResource? {
        switch notice {
        case let .paymentProblem(graceEndsAt?):
            .homeAccessNoticePaymentDeadlineMessage(graceEndsAt.formatted(.dateTime.day().month(.abbreviated)))
        case .paymentProblem(nil): .homeAccessNoticePaymentMessage
        case .ending(_, canRenew: true): .homeAccessNoticeEndingPayerMessage
        case .ending(_, canRenew: false): nil
        case let .running(renewsAt, _):
            .homeAccessNoticeRunningMessage(renewsAt.formatted(.dateTime.day().month(.wide).year()))
        }
    }

    private var buttonTitle: LocalizedStringResource? {
        switch notice {
        case .paymentProblem: .homeAccessNoticePaymentButton
        case .ending(_, canRenew: true): .homeAccessNoticeEndingButton
        case .ending(_, canRenew: false): nil
        case .running: .homeAccessNoticeRunningButton
        }
    }
}
