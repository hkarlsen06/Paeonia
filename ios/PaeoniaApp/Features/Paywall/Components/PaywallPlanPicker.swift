import SwiftUI

/// The plans as cards, each with its own price, so both can be compared without
/// switching. Prices show as placeholders until the App Store answers.
struct PaywallPlanPicker: View {
    let plans: [PaywallPlanOption]
    let isLoading: Bool
    @Binding var selection: PaeoniaBillingPeriod

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            ForEach(plans) { plan in
                PaywallPlanCard(
                    plan: plan,
                    isSelected: plan.period == selection,
                    isLoading: isLoading
                ) {
                    guard selection != plan.period else { return }
                    PaeoniaHaptics.selection()
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                        selection = plan.period
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(.paywallBillingPicker))
    }
}

private struct PaywallPlanCard: View {
    let plan: PaywallPlanOption
    let isSelected: Bool
    let isLoading: Bool
    let onSelect: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.compactPaywall) private var compact

    private var metrics = PaywallRowMetrics()

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
    }

    var body: some View {
        Button(action: onSelect) {
            label
                .padding(.horizontal, PaeoniaSpacing.space16)
                .padding(.vertical, compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space16)
                .background(isSelected ? Color.paeoniaSurfacePrimary : Color.paeoniaSurfaceSecondary, in: shape)
                .overlay {
                    shape.strokeBorder(
                        isSelected ? Color.paeoniaAccentPrimary : Color.paeoniaBorder,
                        lineWidth: isSelected ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
                    )
                }
                .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var label: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: PaeoniaSpacing.space12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(isSelected ? .paeoniaAccentPrimary : .paeoniaTextTertiary)
                .frame(width: metrics.selectionWidth)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)

            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    inlineDetails(stackedBadge: false)
                    inlineDetails(stackedBadge: true)
                }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    details(stackedBadge: true)
                    priceColumn(alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
    }

    private func inlineDetails(stackedBadge: Bool) -> some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            details(stackedBadge: stackedBadge)
                .frame(maxWidth: .infinity, alignment: .leading)
            priceColumn(alignment: .trailing)
        }
        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
    }

    private func details(stackedBadge: Bool) -> some View {
        let nameLayout = stackedBadge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            nameLayout {
                Text(plan.period.planName)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                if let savingsPercent = plan.savingsPercent {
                    savingsBadge(savingsPercent)
                }
            }
            if let perMonth = plan.monthlyEquivalent {
                Text(verbatim: "\(perMonth.text)\(String(localized: .paywallPeriodMonthlyCompact))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
    }

    private func priceColumn(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: PaeoniaSpacing.space2) {
            Text(plan.price?.text ?? "000 kr")
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .monospacedDigit()

            Text(plan.period.perPeriodLabel)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .redacted(reason: plan.price == nil ? .placeholder : [])
        .accessibilityHidden(plan.price == nil)
        // An unavailable price says so on the button below. Here it only leaves out
        // a placeholder that would never fill in.
        .opacity(plan.price == nil && !isLoading ? 0 : 1)
    }

    private func savingsBadge(_ percent: Int) -> some View {
        let percentText = (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)))
        return Text(.paywallPlanSave(percentText))
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space4)
            .background(.paeoniaAccentWell, in: .rect(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
    }
}
