import SwiftUI

/// A small ring that fills as the couple answers a topic together.
struct TopicProgressRing: View {
    let progress: Double
    let tint: Color
    var size: CGFloat = 16
    var lineWidth: CGFloat = 2.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.paeoniaTextPrimary.paeoniaShade(.subtle), lineWidth: lineWidth)
            if progress >= 1 {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: size + lineWidth, weight: .semibold))
                    .foregroundStyle(tint)
                    .transition(.opacity)
            } else {
                Circle()
                    .trim(from: 0, to: max(0, progress))
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(progress > 0 ? 1 : 0)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: progress)
        .accessibilityHidden(true)
    }
}

/// The ring and the line under a topic's name: how far the couple has come, or how
/// many questions it has.
struct TopicProgressLine: View {
    let topic: TopicSummary
    var ringSize: CGFloat = 16

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            TopicProgressRing(progress: topic.progress, tint: TopicStyle.tint(for: topic.id), size: ringSize)
            Text(text)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .paeoniaRollingNumber(Double(topic.togetherCount))
                .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment, value: topic.togetherCount)
        }
    }

    private var text: LocalizedStringResource {
        if topic.isFinished { return .topicsProgressFinished }
        if topic.togetherCount == 0 { return .topicsProgressQuestionCount(topic.totalCount) }
        return .topicsProgressTogether(topic.togetherCount, topic.totalCount)
    }
}

/// A capsule on a topic card, such as "2 for you".
struct TopicBadge: View {
    let text: LocalizedStringResource

    var body: some View {
        Text(text)
            .font(PaeoniaTypography.caption.weight(.bold))
            .foregroundStyle(.paeoniaTextInverse)
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space4)
            .background(.paeoniaTextPrimary, in: Capsule())
    }
}
