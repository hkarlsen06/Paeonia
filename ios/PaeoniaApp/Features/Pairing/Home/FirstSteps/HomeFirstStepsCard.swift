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
    enum Place {
        /// The things to try, in the middle of the screen, with an outline for a moment.
        case thingsToTry
        /// The top of Us, where the partner is. The things to try stay in their place further down.
        case partner
    }

    let place: Place
    var isPending = true
    /// False while Us is only being made ready behind the pairing celebration. The card
    /// takes its place, and takes it again once the person is on the way.
    var isAwaited = true
    var allowsLoadingQuestion = false

    init(place: Place = .thingsToTry) {
        self.place = place
    }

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

/// The Us card after the first day with a few things to try together. Each row opens its
/// feature and ticks itself off once the thing is done. Once every row is done and the person
/// sees the card, the list clears, a big check lands with the petal shower, and the card
/// closes itself (`playFinish`). It never scrolls Us to get seen. The person can also hide it
/// or swipe it away at any time.
struct HomeFirstStepsCard: View {
    let steps: HomeFirstSteps
    let partnerName: String
    var isCovered = false
    var needsMapColumn = false
    var onOpen: (HomeFirstStep) -> Void = { _ in }
    /// The finish moment is over, or the person hid the card.
    var onFinished: () -> Void = {}

    private enum FinishPhase: Equatable {
        /// Rows are left to do.
        case idle
        /// Every row is done. The card waits until it is in sight with nothing over it.
        case waiting
        /// The list shrinks away.
        case clearing
        /// The check is in.
        case checked
        /// `onFinished` ran. The check stays while Us takes the card away.
        case finished
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dailyFlowIsPresented) private var flowIsPresented
    @Environment(\.launchContentRevealed) private var launchContentRevealed
    @Environment(\.petalShower) private var petalShower
    @Environment(\.homeScrollProxy) private var scrollProxy
    @Environment(\.firstStepsSpotlight) private var landing
    @Environment(\.homeIsMapColumn) private var isMapColumn
    @Environment(UsArrival.self) private var arrival: UsArrival?
    @State private var isSpotlit = false
    @State private var hasSize = false
    @ScaledMetric(relativeTo: .largeTitle) private var checkSize: CGFloat = 72
    @State private var phase = FinishPhase.idle
    @State private var isAppeared = false
    /// Most of the card is on screen.
    @State private var isInView = false
    @State private var momentTask: Task<Void, Never>?
    private static let scrollID = "home.firstSteps"

    private var canPosition: Bool {
        hasSize && !isCovered && needsMapColumn == isMapColumn && landing?.isPending == true
    }

    /// The celebration's ring draws the outline until it has landed on the card.
    private var showsOutline: Bool { isSpotlit && arrival?.drawsOutline != true }

    /// The person can see the card, so its finish moment can play.
    private var isSeen: Bool {
        isAppeared && isInView && launchContentRevealed && landing == nil
            && !isCovered && !flowIsPresented && scenePhase == .active
    }

    var body: some View {
        PaeoniaCard {
            list
        }
        // Over the card's own frame, so the card keeps its height until Us removes it.
        .overlay { finishedMark }
        .overlay {
            RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                .strokeBorder(Color.paeoniaAccentPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
                .opacity(showsOutline ? 1 : 0)
                .allowsHitTesting(false)
        }
        .id(Self.scrollID)
        .onGeometryChange(for: Bool.self) { proxy in
            // On a wide iPad the initial full-width page is replaced by the
            // map's card column. Only the latter may claim the destination.
            let width = proxy.bounds(of: .scrollView)?.width ?? proxy.size.width
            return proxy.size.height > 0 && width > 0 && width < PaeoniaSpacing.wideLayoutMinWidth
        } action: { hasSize = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if arrival?.isActive == true, arrival?.landsOnCard == true { arrival?.cardFrame = frame }
        }
        .task(id: [canPosition, landing?.isAwaited == true]) {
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
            guard !Task.isCancelled, landing.isPending, landing.isAwaited else { return }
            landing.isPending = false
        }
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return true }
            let shown = viewport.intersection(CGRect(origin: .zero, size: proxy.size)).height
            // At the largest text sizes the card can be taller than the screen.
            return shown > 0 && shown >= 0.6 * min(proxy.size.height, viewport.height)
        } action: { isInView = $0 }
        .onChange(of: steps.isComplete, initial: true) { _, isComplete in
            guard isComplete, phase == .idle else { return }
            phase = .waiting
            scheduleFinishIfSeen()
        }
        .onChange(of: isSeen) { scheduleFinishIfSeen() }
        .onAppear { isAppeared = true }
        .onDisappear {
            isAppeared = false
            // A moment that already started finishes at once, so it never replays half
            // done. One still waiting keeps waiting for the card to come back.
            switch phase {
            case .clearing, .checked: finish()
            case .idle, .waiting, .finished: momentTask?.cancel()
            }
        }
        .task(id: showsOutline) {
            guard showsOutline else { return }
            AccessibilityNotification.Announcement(String(localized: .homeFirstStepsTitle)).post()
            try? await Task.sleep(for: .milliseconds(1_800))
            withAnimation(PaeoniaMotion.meaningfulMoment) { isSpotlit = false }
        }
    }

    private var isListCleared: Bool {
        switch phase {
        case .idle, .waiting: false
        case .clearing, .checked, .finished: true
        }
    }

    private var isChecked: Bool {
        switch phase {
        case .checked, .finished: true
        case .idle, .waiting, .clearing: false
        }
    }

    private var list: some View {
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
            .opacity(isListCleared ? 0 : 1)
            .animation(clearing(order: 0), value: isListCleared)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(HomeFirstStep.allCases.enumerated()), id: \.element) { index, step in
                    Button { onOpen(step) } label: { row(step) }
                        .buttonStyle(.paeoniaPressableRow)
                        .accessibilityValue(Text(steps.isDone(step) ? .homeFirstStepsDone : .homeFirstStepsNotDone))
                        .accessibilityIdentifier("home.firstSteps.\(step.rawValue)")
                        .opacity(isListCleared ? 0 : 1)
                        .animation(clearing(order: index + 1), value: isListCleared)
                }
            }
        }
        .scaleEffect(isListCleared && !reduceMotion ? 0.86 : 1)
        .allowsHitTesting(!isListCleared)
        .accessibilityHidden(true, isEnabled: isListCleared)
    }

    /// Each part of the list fades a beat after the one above it.
    private func clearing(order: Int) -> Animation {
        PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionDefault)
            .delay(reduceMotion ? 0 : Double(order) * 0.04)
    }

    private var finishedMark: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: checkSize))
                .foregroundStyle(.paeoniaSuccess)
                .symbolEffect(.bounce, value: isChecked && !reduceMotion)
                .accessibilityHidden(true)
            Text(.homeFirstStepsFinished)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .scaleEffect(isChecked || reduceMotion ? 1 : 0.9)
        .opacity(isChecked ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(!isChecked)
    }

    // MARK: Finish moment

    /// Starts a waiting moment once the person sees the card. Otherwise it holds off, and
    /// a later change tries again.
    private func scheduleFinishIfSeen() {
        guard phase == .waiting else { return }
        momentTask?.cancel()
        guard isSeen else { return }
        momentTask = Task { await playFinish() }
    }

    /// Waits for the tab switch or the sheet closing to land on the card. Then the list
    /// shrinks away, the check springs in with the petal shower, and it holds long enough
    /// to read before the card closes for good. With Reduce Motion the list crossfades to
    /// the check, and the shower plays only its haptic.
    private func playFinish() async {
        try? await Task.sleep(for: .milliseconds(550))
        guard !Task.isCancelled else { return }
        if !reduceMotion {
            withAnimation(PaeoniaMotion.heroMorph) { phase = .clearing }
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
        }
        withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.celebrationReveal) {
            phase = .checked
        }
        petalShower(seed: "homeFirstSteps")
        AccessibilityNotification.Announcement(String(localized: .homeFirstStepsFinished)).post()
        try? await Task.sleep(for: .milliseconds(2_600))
        guard !Task.isCancelled else { return }
        finish()
    }

    private func finish() {
        momentTask?.cancel()
        momentTask = nil
        phase = .finished
        onFinished()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(.homeFirstStepsTitle)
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
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
        .contentShape(Rectangle())
    }

    private func title(for step: HomeFirstStep) -> LocalizedStringResource {
        switch step {
        case .decoration: .homeFirstStepsDecoration
        case .game: .homeFirstStepsGame(partnerName)
        case .memory: .homeFirstStepsMemory
        case .countdown: .homeFirstStepsCountdown
        case .camera: .homeFirstStepsCamera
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
