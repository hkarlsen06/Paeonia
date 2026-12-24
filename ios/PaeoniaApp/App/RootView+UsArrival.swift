import SwiftUI

/// The way from the inviter's pairing celebration into Us (`UsArrival`). A joiner goes on to
/// the first day, and a reunion goes back to Us as it was.
extension RootView {
    /// The celebration on screen ends onboarding on Us, with nothing left to check first.
    var celebrationOpensUs: Bool {
        viewModel.isPairingCelebrationPresented && !viewModel.celebrationLeadsToFirstDay
            && !viewModel.isReunionCelebration && mayPresentProtectedContent
    }

    /// Builds Us behind the settled celebration, already standing where it opens.
    func prepareUs() {
        guard celebrationOpensUs, isLaunchIntroComplete, !usArrival.isActive else { return }
        spotlightFirstSteps()
        permissionPrimerCoordinator.firstStepsSpotlight?.isAwaited = false
        usArrival.prepare()
    }

    /// Answers Continue at once. The celebration goes when the portraits have reached the
    /// heart, because that and a Us still to be built take the main thread for a moment.
    func leaveCelebrationForUs() {
        Task {
            try? await Task.sleep(for: .seconds(UsArrival.gatherDuration))
            guard usArrival.link != nil else { return }
            // Something else closed the celebration meanwhile, so there is nothing to open from.
            guard viewModel.isPairingCelebrationPresented else {
                cancelUsArrival()
                return
            }
            openUsFromCelebration()
        }
    }

    /// Takes the celebration away. Us opens behind whatever covers it once it is in place (`openUs`).
    func openUsFromCelebration() {
        if usArrival.isActive { usArrival.hold() }
        viewModel.dismissPairingCelebration()
        if let landing = permissionPrimerCoordinator.firstStepsSpotlight, !landing.isAwaited {
            landing.isAwaited = true
        } else {
            spotlightFirstSteps()
        }
    }

    /// Us opens on the things to try. Someone who wrote their partner a letter has just met them, so
    /// theirs opens at the top, on the partner.
    func spotlightFirstSteps() {
        let place = waitingLetter?.isForCouple == true ? FirstStepsLanding.Place.partner : .thingsToTry
        usArrival.landsOnCard = place == .thingsToTry
        permissionPrimerCoordinator.spotlightFirstSteps(
            afterCheckFor: mayPresentProtectedContent ? nil : viewModel.currentActiveCoupleID, place: place
        )
    }

    func followingUsArrival(on content: some View) -> some View {
        content
            .environment(usArrival)
            .overlay {
                if let link = usArrival.link {
                    UsArrivalLink(arrival: usArrival, link: link)
                        .transition(.identity)
                }
            }
            .task(id: UsArrivalHold(isHolding: usArrival.isHolding, tabsAreReady: usArrival.tabsAreReady)) {
                await openUs()
            }
            .onChange(of: viewModel.state == .paired && mayPresentProtectedContent) { _, mayGoOn in
                if !mayGoOn { cancelUsArrival() }
            }
            // Another phone can end the first day while the celebration is up here.
            .onChange(of: celebrationOpensUs) { _, opensUs in
                if !opensUs, usArrival.isPreparing { cancelUsArrival() }
            }
    }

    private func openUs() async {
        guard usArrival.isHolding else { return }
        guard usArrival.tabsAreReady else {
            // The tabs stop waiting by themselves. This only keeps the heart from staying for good.
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            usArrival.finish()
            return
        }
        // Draw Us under the plum first, so the ring opens without losing frames to it.
        usArrival.uncoverTabs()
        await FirstStepsLanding.nextLayout()
        await FirstStepsLanding.nextLayout()
        guard !Task.isCancelled else { return }
        // The give screen covers Us then, and fades by itself. There is no heart to open from.
        guard usArrival.link != nil else {
            usArrival.finish()
            return
        }
        usArrival.open(reduceMotion: reduceMotion)
        do { try await Task.sleep(for: .seconds(UsArrival.pageDelay + UsArrival.pageDuration + 0.05)) } catch { return }
        usArrival.finish()
    }

    private func cancelUsArrival() {
        guard usArrival.isActive else { return }
        if let landing = permissionPrimerCoordinator.firstStepsSpotlight, !landing.isAwaited {
            landing.isPending = false
        }
        usArrival.finish()
    }
}

private struct UsArrivalHold: Hashable {
    let isHolding: Bool
    let tabsAreReady: Bool
}
