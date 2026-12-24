import SwiftUI

/// The first question on the invite screen: a tool the inviter opens, so it is a
/// pressable card. When it turns done the card pops and hearts rise from its trailing mark.
struct InviterFirstDayRow<Leading: View, Trailing: View>: View {
    /// A small line above the title.
    var overline: LocalizedStringResource?
    let title: LocalizedStringResource
    var titleFont = PaeoniaTypography.bodyEmphasis
    let subtitle: LocalizedStringResource?
    let isDone: Bool
    /// Set for the completion beat. A new id plays it again.
    let completion: InviterFirstDayModel.Completion?
    let action: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var burstSize: CGFloat = 56

    var body: some View {
        // Read here, since the keyframe closure can't read view state.
        let pops = !reduceMotion

        Button(action: action) {
            label(showsBurst: pops)
        }
        .buttonStyle(.paeoniaPressableCard)
        .modifier(InviterFirstDayRowPop(trigger: completion?.id, pops: pops))
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isDone)
        .accessibilityElement(children: .combine)
    }

    private func label(showsBurst: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    HStack {
                        leading
                        Spacer()
                        check(showsBurst: showsBurst)
                    }
                    copy
                }
            } else {
                HStack(spacing: PaeoniaSpacing.space12) {
                    leading
                    copy
                    check(showsBurst: showsBurst)
                }
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .background(.paeoniaSurfaceSecondary, in: shape)
        .overlay {
            shape.strokeBorder(
                isDone ? Color.paeoniaSuccess.paeoniaShade(.medium) : .clear,
                lineWidth: PaeoniaRadius.strokeDefault
            )
        }
        .contentShape(shape)
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            if let overline {
                Text(overline)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }

            Text(title)
                .font(titleFont)
                .foregroundStyle(.paeoniaTextPrimary)
                .contentTransition(.opacity)

            if let subtitle {
                Text(subtitle)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .contentTransition(.opacity)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func check(showsBurst: Bool) -> some View {
        trailing
            .background {
                if let completion, showsBurst {
                    MilestoneHeartBurst(unit: min(burstSize, 72))
                        .id(completion.id)
                }
            }
    }
}

/// The card's pop when it turns done. A non-generic modifier, so the keyframe
/// closure doesn't capture the row's view types.
private struct InviterFirstDayRowPop: ViewModifier {
    let trigger: UUID?
    let pops: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(1), trigger: trigger) { content, scale in
            content.scaleEffect(pops ? scale : 1)
        } keyframes: { _ in
            SpringKeyframe(1.04, duration: 0.18, spring: .snappy)
            SpringKeyframe(1, duration: 0.5, spring: .bouncy)
        }
    }
}

/// The plum tile at the start of a row.
struct InviterFirstDayRowIcon: View {
    let systemImage: String

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        Image(systemName: systemImage)
            .font(.title3.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(width: min(size, 56), height: min(size, 56))
            .background(
                .paeoniaAccentWell,
                in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// A check once the item is done, and a chevron before. A spinner while the item loads
/// because the row was tapped. VoiceOver skips it, since the row's subtitle says the same.
struct InviterFirstDayCheck: View {
    let isDone: Bool
    var isLoading = false

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .tint(.paeoniaAccentPrimary)
            } else {
                Image(systemName: isDone ? "checkmark.circle.fill" : "chevron.right")
                    .font(isDone ? .title2.weight(.semibold) : .body.weight(.semibold))
                    .foregroundStyle(isDone ? .paeoniaSuccess : .paeoniaTextTertiary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isDone)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(minWidth: min(size, 44), minHeight: min(size, 44))
        .accessibilityHidden(true)
    }
}
