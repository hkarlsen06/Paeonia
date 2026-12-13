import SwiftUI

extension EnvironmentValues {
    @Entry var compactPaywall = false
}

/// The scrolling part of the paywall: what Paeonia is, what you get, and the plans.
/// It cascades in like the profile screen before it, once
/// `isEntranceReady` says the prices are in or have taken too long.
struct PaywallContentView: View {
    let audience: PaywallAudience
    let drawing: PaywallHeader.Drawing
    let hidesHeaderMark: Bool
    let plans: [PaywallPlanOption]
    let isLoadingPlans: Bool
    let trialReminder: PaywallTrialReminder?
    let isEntranceReady: Bool
    @Binding var billingPeriod: PaeoniaBillingPeriod

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.compactPaywall) private var compact

    var body: some View {
        VStack(spacing: compact ? PaeoniaSpacing.space16 : PaeoniaSpacing.space24) {
            PaywallHeader(
                audience: audience,
                drawing: drawing,
                hidesMark: hidesHeaderMark,
                isEntranceReady: isEntranceReady
            )

            PaywallFeatureList(features: audience.features)
                .screenEntrance(order: 2, isReady: isEntranceReady)

            // Someone whose payment Apple is still retrying fixes it in the App
            // Store, so there is nothing here to buy.
            if !audience.asksToUpdatePayment {
                plansSection
                    .screenEntrance(order: 3, isReady: isEntranceReady)
            }
        }
    }

    private var plansSection: some View {
        VStack(spacing: compact ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) {
            PaywallPlanPicker(plans: plans, isLoading: isLoadingPlans, selection: $billingPeriod)

            if let trialReminder {
                trialReminderLine(trialReminder)
            } else if isLoadingPlans {
                trialReminderLine(.undated)
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
            }
        }
        // Prices that come in after the drop grow the cards instead of jumping.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isLoadingPlans)
    }

    private func trialReminderLine(_ reminder: PaywallTrialReminder) -> some View {
        Label {
            switch reminder {
            case let .dated(trialEnd, reminderDay?):
                Text(.paywallTrialReminderDated(Self.dayText(trialEnd), Self.dayText(reminderDay)))
            case let .dated(trialEnd, nil):
                Text(.paywallTrialEnds(Self.dayText(trialEnd)))
            case .undated:
                Text(.paywallTrialReminder)
            }
        } icon: {
            Image(systemName: "bell.fill")
                .foregroundStyle(.paeoniaOrnament)
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PaeoniaSpacing.space4)
    }

    /// "7 November", or "7. november" in Norwegian.
    private static func dayText(_ date: Date) -> String {
        let format = Date.FormatStyle.dateTime.day().month(.wide)
        let thisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(thisYear ? format : format.year())
    }
}

/// What a subscription opens, one line per feature. The same features the welcome
/// screen describes, kept short here so the plans stay in view.
private struct PaywallFeatureList: View {
    let features: [PaywallFeature]

    private var metrics = PaywallRowMetrics()
    @Environment(\.compactPaywall) private var compact
    private var iconSize: CGFloat { metrics.selectionWidth + (compact ? 0 : PaeoniaSpacing.space8) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? PaeoniaSpacing.space4 : PaeoniaSpacing.space8) {
            ForEach(features, id: \.self) { feature in
                HStack(spacing: compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space8) {
                    Image(systemName: feature.systemImage)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.semibold)
                        .foregroundStyle(.paeoniaOrnament)
                        .frame(width: iconSize * 0.56, height: iconSize * 0.56)
                        .frame(width: iconSize, height: iconSize)
                        .background(Color.paeoniaOrnament.paeoniaShade(.subtle), in: Circle())
                        .accessibilityHidden(true)

                    Text(feature.title)
                        .font(PaeoniaTypography.body.weight(.medium))
                        .foregroundStyle(.paeoniaTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, compact ? PaeoniaSpacing.space16 : PaeoniaSpacing.space12)
    }
}

/// Feature titles and plan names start on the same edge, including at larger sizes.
struct PaywallRowMetrics: DynamicProperty {
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 24

    var selectionWidth: CGFloat { min(symbolWidth, PaeoniaSpacing.space32) }
}
