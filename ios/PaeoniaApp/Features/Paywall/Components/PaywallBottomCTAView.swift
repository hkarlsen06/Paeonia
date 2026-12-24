import SwiftUI

/// How someone not paired yet joins their partner from the paywall.
struct PaywallInviteEntry {
    /// Opens the sheet for typing the partner's code.
    let openCodeSheet: () -> Void
    /// Joins with the code in a link the person pasted.
    let joinWithLinkCode: (PendingJoinInvite) -> Void
}

/// The paywall's purchase controls: the button that buys, the billing terms right
/// under it, and, for someone not paired yet, a way to join a partner instead.
struct PaywallBottomCTAView: View {
    let title: LocalizedStringResource
    /// Billing terms (price, period, trial) shown right under the button that buys.
    let caption: String?
    /// That Paeonia says when the trial is about to end. Nil without a trial.
    let trialReminder: LocalizedStringResource?
    let isEnabled: Bool
    let isPurchasing: Bool
    let isLoadingPrices: Bool
    /// The purchase went through and the next screen is on its way.
    /// The button says so and stays put instead of offering to buy again.
    let isDone: Bool
    let onPrimaryAction: () -> Void
    let invite: PaywallInviteEntry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBusy: Bool { isPurchasing || isLoadingPrices }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            primaryCTA
            VStack(spacing: PaeoniaSpacing.space4) {
                captionLine
                trialReminderLine
            }
            inviteButton
        }
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, invite == nil ? PaeoniaSpacing.space8 : 0)
        .onboardingBottomBarFade()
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

    /// While prices load, a placeholder holds the terms' place, so the bar doesn't
    /// grow under the plans when they arrive.
    @ViewBuilder
    private var captionLine: some View {
        if let caption = caption ?? (isBusy ? Self.placeholderCaption : nil) {
            Text(caption)
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
                .redacted(reason: self.caption == nil ? .placeholder : [])
                .accessibilityHidden(self.caption == nil)
        }
    }

    @ViewBuilder
    private var trialReminderLine: some View {
        let isPlaceholder = trialReminder == nil && isLoadingPrices
        if let reminder = trialReminder ?? (isPlaceholder ? .paywallTrialReminder : nil) {
            Text(reminder)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .redacted(reason: isPlaceholder ? .placeholder : [])
                .accessibilityHidden(isPlaceholder)
        }
    }

    private static var placeholderCaption: String {
        "000 kr \(String(localized: .paywallPeriodMonthly))"
    }

    @ViewBuilder
    private var inviteButton: some View {
        if let invite {
            InviteLinkPasteChoice(
                placement: .paywall,
                onJoinLink: invite.joinWithLinkCode,
                openCodeSheet: invite.openCodeSheet
            )
        }
    }
}
