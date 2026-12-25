import SwiftUI

/// How someone not paired yet joins their partner from the paywall.
struct PaywallInviteEntry {
    /// Opens the sheet for typing the partner's code.
    let openCodeSheet: () -> Void
    /// Joins with the code in a link the person pasted.
    let joinWithLinkCode: (PendingJoinInvite) -> Void
}

/// The paywall's purchase controls: the billing terms, and right under them the button that buys.
/// The button stands last, so nothing small hangs below the heaviest thing on the screen.
struct PaywallBottomCTAView: View {
    let title: LocalizedStringResource
    /// The trial, the price and that it renews, right above the button that buys. Nil when
    /// nothing is for sale.
    let caption: String?
    /// The same line for every plan, so its room fits the longest and the bar keeps its height when the person picks
    /// the other plan.
    let planCaptions: [String]
    let isEnabled: Bool
    let isPurchasing: Bool
    let isLoadingPrices: Bool
    /// The purchase went through and the next screen is on its way.
    /// The button says so and stays put instead of offering to buy again.
    let isDone: Bool
    let onPrimaryAction: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBusy: Bool { isPurchasing || isLoadingPrices }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if caption != nil || isBusy {
                billingTerms
            }
            primaryCTA
        }
    }

    private var primaryCTA: some View {
        Button(action: onPrimaryAction) {
            ZStack {
                if isDone {
                    Label {
                        Text(.paywallCtaDone)
                    } icon: {
                        Image(systemName: "checkmark")
                    }
                    .transition(.opacity)
                } else {
                    Text(title)
                        .transition(.opacity)
                }
            }
            // Keep the disabled surface while fetching products. Only a purchase
            // in progress should retain the full primary fill beneath the spinner.
            .modifier(PaeoniaButtonLoadingModifier(
                isLoading: isLoadingPrices && !isDone, spinnerColor: .paeoniaTextSecondary
            ))
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isPurchasing && !isDone, isComplete: isDone))
        .disabled(!isEnabled || isBusy || isDone)
        .animation(PaeoniaMotion.stateChange, value: isBusy)
        .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: isDone)
        .accessibilityLabel(Text(isDone ? .paywallCtaDone : title))
        .accessibilityValue(isBusy && !isDone ? Text(.commonLoading) : Text(verbatim: ""))
        .accessibilityIdentifier("paywall.primaryAction")
    }

    /// What it costs, that it renews, and how to cancel. Norwegian law wants all three seen
    /// here without a scroll.
    private var billingTerms: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            priceLine
            BalancedText(String(localized: .paywallDisclosureCancel))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The trial's line is the longest, so its room is kept from the start. The bar then keeps its
    /// height when the prices arrive. The placeholder lies over that room, because redacted text can
    /// wrap into more lines than the same text.
    private var priceLine: some View {
        ZStack(alignment: .bottom) {
            ForEach(Array((PaywallPresentation.sampleTrialDisclosures + planCaptions).enumerated()), id: \.offset) {
                Text($0.element).hidden()
            }
            if let caption {
                BalancedText(caption)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if caption == nil {
                Text(PaywallPresentation.sampleDisclosure)
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(.paeoniaTextPrimary)
    }
}
