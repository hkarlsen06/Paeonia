import StoreKit
import SwiftUI

/// Tells the buyer why a streak payment was not used, and lets them ask Apple for the money. One that waits for
/// a subscription only says so.
struct UnusedStreakPaymentView: View {
    let payment: UnusedStreakPayment
    let onClose: () -> Void

    @State private var asksApple = false
    @State private var didAskFail = false

    var body: some View {
        PaeoniaReadableScroll(maxWidth: PaeoniaSpacing.focusedContentWidth, fillsHeight: true) {
            VStack(spacing: PaeoniaSpacing.space24) {
                Spacer(minLength: 0)
                VStack(spacing: PaeoniaSpacing.space8) {
                    Text(payment.reason.title)
                        .font(PaeoniaTypography.title)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(payment.reason.text)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                actions
            }
            .padding(.top, PaeoniaSpacing.space32)
            .padding(.bottom, PaeoniaSpacing.space16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackground(.paeoniaSurfacePrimary)
        // The notice comes once, so only its own buttons close it.
        .interactiveDismissDisabled()
        .refundRequestSheet(for: payment.id, isPresented: $asksApple) { result in
            refundAnswered(result)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if payment.reason == .refunded || !payment.reason.isFinal {
            Button(action: onClose) { Text(.streakUnusedPaymentOk) }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
        } else {
            VStack(spacing: PaeoniaSpacing.space12) {
                Button {
                    didAskFail = false
                    asksApple = true
                } label: {
                    Text(.streakUnusedPaymentAskApple)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())

                Button(action: onClose) { Text(.commonClose) }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                    .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)

                Text(didAskFail ? .commonActionFailedMessage : .streakUnusedPaymentAppleDecides)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(didAskFail ? .paeoniaErrorText : .paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Apple shows its own receipt for a request, so the notice is done. A closed sheet leaves it open.
    private func refundAnswered(
        _ result: Result<StoreKit.Transaction.RefundRequestStatus, StoreKit.Transaction.RefundRequestError>
    ) {
        switch result {
        case .success(.success), .failure(.duplicateRequest):
            onClose()
        case .success:
            break
        case .failure:
            didAskFail = true
            AccessibilityNotification.Announcement(String(localized: .commonActionFailedMessage)).post()
        }
    }
}

private extension UnusedStreakPayment.Reason {
    var title: LocalizedStringResource {
        isFinal ? .streakUnusedPaymentTitle : .streakUnusedPaymentWaitsTitle
    }

    var text: LocalizedStringResource {
        switch self {
        case .streakGone: .streakUnusedPaymentReasonGone
        case .tooLate: .streakUnusedPaymentReasonLate
        case .alreadyBack: .streakUnusedPaymentReasonAlreadyBack
        case .otherRelationship: .streakUnusedPaymentReasonOtherRelationship
        case .refunded: .streakUnusedPaymentReasonRefunded
        case .needsSubscription: .streakUnusedPaymentReasonNeedsSubscription
        }
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            UnusedStreakPaymentView(payment: UnusedStreakPayment(id: 1, reason: .tooLate), onClose: {})
        }
        .preferredColorScheme(.dark)
}
#endif
