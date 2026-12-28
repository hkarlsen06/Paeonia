import SwiftUI

/// Keys the card's load. The card shows only once the games and topics have loaded,
/// which wait for the cold-launch intro, so its own reads wait for it too.
private struct FirstStepsLoadKey: Hashable {
    var coupleID: UUID?
    var userID: UUID?
    var introComplete: Bool
    var hasFinishedFirstDay: Bool
}

/// Home's "Things to try together" card after the first day: which rows are done, read
/// from the tabs' own view models, and where each row goes.
extension MainTabView {
    /// The card Home shows, or nil to hide it.
    var firstSteps: HomeFirstSteps? {
        HomeFirstSteps.card(
            progress: firstStepsModel.progress, observed: observedFirstSteps, failed: failedFirstSteps,
            isRemembered: firstStepsModel.isRemembered
        )
    }

    /// Loads the couple's saved card and ticks each row for good the first time it is seen done.
    func followingFirstSteps(on content: some View) -> some View {
        content
            // Position the measured list while the first layout is still hidden.
            .environment(\.firstStepsSpotlight, landingStage == .positioning ? firstStepsLanding : nil)
            .background {
                // Nothing on Us is in reach behind the celebration, so a touch there changes nothing.
                if firstStepsLanding?.isPending == true, !isBehindCelebration {
                    PaeoniaWindowTouches { down in
                        if down { firstStepsLanding?.isPending = false }
                    }
                    .allowsHitTesting(false)
                }
            }
            .task(id: LandingWait(stage: landingStage, isAwaited: firstStepsLanding?.isAwaited == true)) {
                await finishMissingLanding()
            }
            .onChange(of: selection.wrappedValue) { _, tab in
                guard tab != .us else { return }
                firstStepsLanding?.isPending = false
            }
            // After the first day the person lands on the card, which waits for its rows as before.
            .onChange(of: identity.coupleID, initial: true) { _, coupleID in
                if firstStepsLanding == nil { firstStepsModel.remember(coupleID: coupleID) }
            }
            .task(id: firstStepsLoadKey) {
                guard firstStepsLoadKey.introComplete else { return }
                await firstStepsModel.load(
                    coupleID: identity.coupleID, ownerUserID: identity.currentUserID,
                    firstDayIsEnding: isBehindCelebration
                )
            }
            .onChange(of: observedDoneFirstSteps, initial: true) { _, doneSteps in
                firstStepsModel.record(doneSteps)
            }
            .task(id: canIntroduceYouButton) {
                guard canIntroduceYouButton else { return }
                // Once the launch has come to rest.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                models.youPage.introduceButton()
            }
    }

    /// Us is in front with nothing over it, for the outline that shows where You went.
    private var canIntroduceYouButton: Bool {
        models.youPage.isIntroductionDue && coupleChatPeekIsWelcome && tabsRevealed
            && firstStepsLanding == nil && !AppLockModel.shared.isCovering
    }

    private enum LandingStage {
        case inactive, loading, positioning
        /// Us opens at the top, so there is nothing to position.
        case atTop
    }

    private struct LandingWait: Hashable {
        let stage: LandingStage
        let isAwaited: Bool
    }

    private var landingStage: LandingStage {
        guard firstStepsLanding?.isPending == true, isHomeLayoutSettled,
              !isWaitingForPassThrough else { return .inactive }
        guard firstStepsLanding?.place != .partner else { return .atTop }
        guard firstSteps != nil else { return .loading }
        if dailyChallengeViewModel.homeCardState.kind == .loading,
           firstStepsLanding?.allowsLoadingQuestion != true { return .loading }
        return .positioning
    }

    // A slow first render can exhaust Home's deadline. Let a pending local
    // read of the question above the checklist finish before measuring it.
    private func finishMissingLanding() async {
        let stage = landingStage
        guard stage != .inactive, let landing = firstStepsLanding, landing.isAwaited else { return }
        guard selection.wrappedValue == .us, stage != .atTop, firstStepsModel.progress?.isClosed != true else {
            landing.isPending = false
            return
        }
        await FirstStepsLanding.nextLayout()
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard !Task.isCancelled, stage == landingStage else { return }
        if stage == .loading, firstSteps != nil {
            landing.allowsLoadingQuestion = true
        } else {
            // A missing row or unavailable scroll view should never block Us.
            landing.isPending = false
        }
    }

    func openFirstStep(_ step: HomeFirstStep) {
        switch step {
        case .decoration:
            models.youPage.showWayToDecoration()
        case .game:
            selection.wrappedValue = .games
        case .memory:
            selection.wrappedValue = .memories
            if firstSteps?.isDone(.memory) == false {
                memoriesPath = []
                memoriesViewModel.startNewMemory(adding: [], for: identity.currentUserID)
            }
        case .countdown:
            if firstSteps?.isDone(.countdown) == false {
                coupleDatesViewModel.requestNewCountdown()
            } else {
                coupleDatesViewModel.requestTimeline()
            }
        case .camera:
            selectTab(.camera)
        case .topic:
            openTopics()
        }
    }

    /// The card is due once the first day is over. Home is already up for the joiner's
    /// first question, so the card loads again when that question closes.
    func finishFirstDay() {
        actions.firstDayQuestionClosed()
        hasFinishedFirstDay = true
    }

    func closeFirstSteps() {
        let offersUndo = firstSteps?.isComplete == false
        firstStepsModel.close()
        guard offersUndo, let coupleID = identity.coupleID else { return }
        bannerCenter.show(PaeoniaBannerContent(
            style: .info,
            title: String(localized: .homeFirstStepsHidden),
            message: String(localized: .homeFirstStepsUndo),
            systemImage: "arrow.uturn.backward",
            action: { [weak firstStepsModel] in firstStepsModel?.undoClose(for: coupleID) },
            timing: .fixed(.seconds(8))
        ), for: .firstSteps)
    }

    private var firstStepsLoadKey: FirstStepsLoadKey {
        FirstStepsLoadKey(
            coupleID: identity.coupleID,
            userID: identity.currentUserID,
            introComplete: loadsMayStart,
            hasFinishedFirstDay: hasFinishedFirstDay
        )
    }

    /// Empty until the saved card has loaded, so rows already done when it loads change
    /// this value and get saved.
    private var observedDoneFirstSteps: Set<HomeFirstStep> {
        guard firstStepsModel.progress != nil else { return [] }
        return Set(observedFirstSteps.filter(\.value).keys)
    }

    /// The rows that failed to load with nothing saved to show. Countdowns and stories come from
    /// this phone's own store, which always answers.
    private var failedFirstSteps: Set<HomeFirstStep> {
        var failed: Set<HomeFirstStep> = []
        if case .unavailable = gamesViewModel.screen { failed.insert(.game) }
        if firstStepsModel.ownMemoryReadFailed { failed.insert(.memory) }
        if topicsViewModel.overviewFailure != nil { failed.insert(.topic) }
        return failed
    }

    /// Each row whose view model has loaded, true when it is done. A row still loading is
    /// left out, so the card waits for it.
    private var observedFirstSteps: [HomeFirstStep: Bool] {
        var observed: [HomeFirstStep: Bool] = [:]
        observed[.decoration] = models.avatarStyling.decorations.own != .none
        if gamesViewModel.screen == .hub {
            observed[.game] = !gamesViewModel.lastPlayed.isEmpty
        }
        if let hasOwnMemory = firstStepsModel.hasOwnMemory {
            observed[.memory] = hasOwnMemory
        }
        if coupleDatesViewModel.hasLoaded {
            observed[.countdown] = !coupleDatesViewModel.dates.countdowns.isEmpty
        }
        if storiesViewModel.hasLoaded, let userID = identity.currentUserID {
            observed[.camera] = cameraTabModel.hasSent
                || storiesViewModel.stories.contains { $0.authorUserID == userID }
        }
        if topicsViewModel.hasLoadedOverview {
            // Counted for this person: a question in "waiting for partner" or "together" has their answer.
            observed[.topic] = topicsViewModel.overview.contains { $0.waitingForPartnerCount + $0.togetherCount > 0 }
        }
        return observed
    }
}
