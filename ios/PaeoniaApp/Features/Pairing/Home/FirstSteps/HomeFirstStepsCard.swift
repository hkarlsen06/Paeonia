import SwiftUI

/// A sheet or cover presented from Us, such as the countdown timeline or story composer.
struct HomeIsCoveredKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// Each handoff can position Home once. Rebuilding a card or returning to Us
/// cannot revive an old request.
@Observable
final class FirstStepsLanding {
    var isPending = true
    var allowsLoadingQuestion = false

    // A task yield can resume before SwiftUI registers the scroll target.
    static func nextLayout() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

extension EnvironmentValues {
    @Entry var homeScrollProxy: ScrollViewProxy?
    @Entry var homeIsMapColumn = false
    @Entry var firstStepsSpotlight: FirstStepsLanding?
}

struct HomeFirstStepsCard: View {
    let steps: HomeFirstSteps
    let partnerName: String
    var isCovered = false
    var needsMapColumn = false
    var onOpen: (HomeFirstStep) -> Void = { _ in }
    var onFinished: () -> Void = {}

    @Environment(\.homeScrollProxy) private var scrollProxy
    @Environment(\.firstStepsSpotlight) private var landing
    @Environment(\.homeIsMapColumn) private var isMapColumn
    @State private var isSpotlit = false
    @State private var hasSize = false
    @State private var isVisible = false
    private static let scrollID = "home.firstSteps"

    private var canPosition: Bool {
        hasSize && !isCovered && needsMapColumn == isMapColumn && landing?.isPending == true
    }

    var body: some View {
        PaeoniaCard {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                HStack(spacing: PaeoniaSpacing.space8) {
                    header
                    Button(action: onFinished) {
                        Text(.homeFirstStepsHide)
                            .font(PaeoniaTypography.body)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .tint(.paeoniaAccentPrimary)
                    .accessibilityLabel(Text(.homeFirstStepsClose))
                    .accessibilityIdentifier("home.firstSteps.hide")
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(HomeFirstStep.allCases, id: \.self) { step in
                        Button { onOpen(step) } label: { row(step) }
                            .buttonStyle(.paeoniaPressableRow)
                            .accessibilityValue(Text(steps.isDone(step) ? .homeFirstStepsDone : .homeFirstStepsNotDone))
                            .accessibilityIdentifier("home.firstSteps.\(step.rawValue)")
                    }
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                .strokeBorder(Color.paeoniaAccentPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
                .opacity(isSpotlit ? 1 : 0)
                .allowsHitTesting(false)
        }
        .id(Self.scrollID)
        .onGeometryChange(for: Bool.self) { proxy in
            // On a wide iPad the initial full-width page is replaced by the
            // map's card column. Only the latter may claim the destination.
            let width = proxy.bounds(of: .scrollView)?.width ?? proxy.size.width
            return proxy.size.height > 0 && width > 0 && width < PaeoniaSpacing.wideLayoutMinWidth
        } action: { hasSize = $0 }
        .task(id: canPosition) {
            // ScrollViewReader registers the target as the layout is committed.
            await FirstStepsLanding.nextLayout()
            guard !Task.isCancelled, canPosition, let landing, let scrollProxy else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollProxy.scrollTo(Self.scrollID, anchor: .center)
                isSpotlit = true
            }
            await FirstStepsLanding.nextLayout()
            guard !Task.isCancelled, landing.isPending else { return }
            landing.isPending = false
        }
        .onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
        .onChange(of: steps.isComplete) { _, complete in
            guard complete, isVisible, !isCovered else { return }
            AccessibilityNotification.Announcement(String(localized: .homeFirstStepsFinished)).post()
        }
        .task(id: isSpotlit) {
            guard isSpotlit else { return }
            AccessibilityNotification.Announcement(String(localized: .homeFirstStepsTitle)).post()
            try? await Task.sleep(for: .milliseconds(1_800))
            withAnimation(PaeoniaMotion.meaningfulMoment) { isSpotlit = false }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(steps.isComplete ? .homeFirstStepsFinished : .homeFirstStepsTitle)
                .font(PaeoniaTypography.collectionTitle)
                .foregroundStyle(.paeoniaTextPrimary)
            Text(.homeFirstStepsProgress(steps.doneCount, steps.totalCount))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .paeoniaRollingNumber(Double(steps.doneCount))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ step: HomeFirstStep) -> some View {
        let isDone = steps.isDone(step)
        return HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(isDone ? .paeoniaSuccess : .paeoniaTextTertiary)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)

            Text(title(for: step))
                .font(PaeoniaTypography.body)
                .foregroundStyle(isDone ? .paeoniaTextSecondary : .paeoniaTextPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            Image(systemName: "chevron.right")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextTertiary)
                .accessibilityHidden(true)
        }
        .narrowsToHomeTiles(.trailing)
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
        .contentShape(Rectangle())
    }

    private func title(for step: HomeFirstStep) -> LocalizedStringResource {
        switch step {
        case .game: .homeFirstStepsGame(partnerName)
        case .memory: .homeFirstStepsMemory
        case .countdown: .homeFirstStepsCountdown
        case .story: .homeFirstStepsStory
        case .topic: .homeFirstStepsTopic
        }
    }
}

#if DEBUG
#Preview {
    HomeFirstStepsCard(
        steps: HomeFirstSteps(doneSteps: [.game, .countdown]),
        partnerName: "Robin"
    )
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}

#Preview("All done") {
    ScrollView {
        HomeFirstStepsCard(
            steps: HomeFirstSteps(doneSteps: Set(HomeFirstStep.allCases)),
            partnerName: "Robin"
        )
        .padding()
    }
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}
#endif
