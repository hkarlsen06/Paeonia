import SwiftUI

/// How someone not paired yet joins their partner from the paywall.
struct PaywallInviteEntry {
    /// Opens the sheet for typing the partner's code.
    let openCodeSheet: () -> Void
    /// Joins with the code in a link the person pasted.
    let joinWithLinkCode: (String) -> Void
}

/// The paywall's purchase controls: the button that buys, the billing terms right
/// under it, and, for someone not paired yet, a way to join a partner instead.
struct PaywallBottomCTAView: View {
    let title: LocalizedStringResource
    /// Billing terms (price, period, trial) shown right under the button that buys.
    let caption: String?
    let isEnabled: Bool
    let isBusy: Bool
    /// The purchase went through and the next screen is on its way.
    /// The button says so and stays put instead of offering to buy again.
    let isDone: Bool
    let onPrimaryAction: () -> Void
    let invite: PaywallInviteEntry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            primaryCTA
            captionLine
            inviteButton
        }
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, invite == nil ? PaeoniaSpacing.space8 : 0)
        .background(barBackground)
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
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isBusy && !isDone, isComplete: isDone))
        .disabled(!isEnabled || isBusy || isDone)
        .animation(PaeoniaMotion.stateChange, value: isBusy)
        .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: isDone)
        .accessibilityLabel(Text(isDone ? .paywallCtaDone : title))
        .accessibilityIdentifier("paywall.primaryAction")
        // A soft tap when the App Store work starts. Success has its own haptic
        // on the paywall, and a cancel should not feel like anything happened.
        .sensoryFeedback(.impact(flexibility: .soft), trigger: isBusy) { _, isNowBusy in
            isNowBusy
        }
    }

    /// While prices load, a placeholder holds the terms' place, so the bar doesn't
    /// grow under the plans when they arrive.
    @ViewBuilder
    private var captionLine: some View {
        if let caption = caption ?? (isBusy ? Self.placeholderCaption : nil) {
            Text(caption)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
                .redacted(reason: self.caption == nil ? .placeholder : [])
        }
    }

    private static var placeholderCaption: String {
        String(localized: .paywallDisclosureSubscription("000 kr \(String(localized: .paywallPeriodMonthly))"))
    }

    @ViewBuilder
    private var inviteButton: some View {
        if let invite {
            InviteLinkPasteChoice(
                minHeight: PaeoniaSpacing.compactButtonHeight,
                pasteIdentifier: "paywall.paste",
                onJoinLink: invite.joinWithLinkCode,
                openCodeSheet: invite.openCodeSheet
            ) {
                Button(action: invite.openCodeSheet) {
                    Text(.paywallInviteEntry)
                        .foregroundStyle(.paeoniaAccentPrimary)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("paywall.haveInviteCode")
            }
            .disabled(isBusy || isDone)
        }
    }

    /// Content scrolling under the buttons fades out instead of being cut off.
    private var barBackground: some View {
        LinearGradient(
            stops: [
                .init(color: Color.paeoniaBackgroundPrimary.opacity(0), location: 0),
                .init(color: Color.paeoniaBackgroundPrimary.paeoniaShade(.dense), location: 0.16),
                .init(color: Color.paeoniaBackgroundPrimary, location: 0.3),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
