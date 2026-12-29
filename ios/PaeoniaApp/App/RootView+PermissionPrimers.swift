import SwiftUI

/// The one-time notification and location primers.
/// `RootPairingPermissionPrimerCoordinator` decides which primer is due; this
/// extension supplies the paired identity, the sheets, and their actions.
extension RootView {
    /// Home shows the portraits and places saved on this phone before the server has approved it.
    var locationIdentity: LocationIdentity {
        guard mayReadProtectedContent else { return LocationIdentity(currentUserID: nil, coupleID: nil) }
        return LocationIdentity(
            currentUserID: viewModel.currentSession.flatMap { UUID(uuidString: $0.id) },
            coupleID: viewModel.currentActiveCoupleID
        )
    }

    /// The paired identity once Home is actually on screen: after launch work,
    /// and never under the pairing celebration or the first day sequence.
    var stablePairedLocationIdentity: LocationIdentity? {
        guard hasFinishedPostLaunchWork, mayPresentProtectedContent,
              viewModel.state == .paired,
              !viewModel.isPairingCelebrationPresented,
              !viewModel.isFirstDayPresented,
              locationIdentity.currentUserID != nil,
              locationIdentity.coupleID != nil
        else {
            return nil
        }

        return locationIdentity
    }

    func isCurrentStableIdentity(_ identity: LocationIdentity) -> Bool {
        !Task.isCancelled && stablePairedLocationIdentity == identity
    }

    /// Runs when Home becomes the stable paired surface. Restores the
    /// server-backed sharing preference that the location primer needs.
    func restorePairedLocationPresentation(for identity: LocationIdentity) async {
        do {
            try await Task.sleep(for: .milliseconds(600))
        } catch {
            return
        }

        await viewModel.synchronizePairedPresentationData()
        guard isCurrentStableIdentity(identity) else { return }

        // Configure again rather than assuming the cache-first task has already
        // settled; both tasks can become eligible after a fast sign-in transition.
        await locationViewModel.configure(identity: identity)
        guard isCurrentStableIdentity(identity) else { return }

        // A fresh install may restore an enabled server preference while iOS
        // permission is undecided. The primer remains the only prompting path.
        await locationViewModel.refreshOwnLocationIfSharingEnabled(
            source: .foregroundOpen,
            mayPromptForAuthorization: false
        )
    }

    /// Nothing asks for permission when the app opens. The primers wait until
    /// the person has answered a question or sent a drawing, and show once the
    /// answer cover or the drawing screen has gone away. Notifications come
    /// first (as the question time step after an answer), then the usage
    /// statistics question, then location, which the Us map also offers. At
    /// most one shows per visit, so each later one waits for a later visit.
    func offerPrimersAfterSharing(_ share: PartnerShare) {
        guard allowsSystemIntegrations,
              !primerShownThisVisit,
              let identity = stablePairedLocationIdentity
        else {
            return
        }

        let interaction = AppInteraction.generation
        Task { @MainActor in
            guard interaction == AppInteraction.generation else { return }
            await offerPrimer(after: share, identity: identity)
            settlePrimerOffer(for: identity)
        }
    }

    private func settlePrimerOffer(for identity: LocationIdentity) {
        // The authorization status read can outlive the paired identity.
        // Never let that stale result resurrect a primer after unpair/sign-out.
        if !isCurrentStableIdentity(identity),
           permissionPrimerCoordinator.presentedIdentity == identity {
            permissionPrimerCoordinator.dismiss()
        }
        if permissionPrimerCoordinator.presentedPrimer != nil {
            primerShownThisVisit = true
        }
    }

    /// Asks the coordinator for the primer that is due, in order.
    private func offerPrimer(after share: PartnerShare, identity: LocationIdentity) async {
        let interaction = AppInteraction.generation
        await permissionPrimerCoordinator.presentNotificationPrimerIfNeeded(
            identity: identity,
            share: share,
            pushAuthorization: pushAuthorization
        )
        guard interaction == AppInteraction.generation, permissionPrimerCoordinator.presentedPrimer == nil,
              isCurrentStableIdentity(identity) else {
            return
        }
        if usageSharing.needsAnswer {
            isUsageQuestionPresented = true
            primerShownThisVisit = true
            return
        }
        permissionPrimerCoordinator.presentLocationPrimerIfNeeded(
            identity: identity,
            sharingStateIsKnown: locationViewModel.hasResolvedSharingPreference,
            sharingEnabled: locationViewModel.sharingEnabled,
            locationAuthorizationState: locationViewModel.authorizationState
        )
    }

    /// The person has read both partners' first answers. The ending takes the place of the
    /// first notification ask, and counts as this visit's ask.
    func offerFirstDayEnding(closesFirstDay: Bool) {
        guard let identity = stablePairedLocationIdentity else {
            return
        }
        Task { @MainActor in
            await permissionPrimerCoordinator.presentFirstDayEnding(
                identity: identity,
                closesFirstDay: closesFirstDay,
                pushAuthorization: pushAuthorization
            )
            settlePrimerOffer(for: identity)
        }
    }

    /// A notification offer stays with the screen where the person shared.
    /// Only choosing Continue asks iOS for permission.
    var notificationOffer: RootPairingPermissionPrimerCoordinator.Primer? {
        switch permissionPrimerCoordinator.presentedPrimer {
        case .notifications, .notificationsWhileWaiting: permissionPrimerCoordinator.presentedPrimer
        default: nil
        }
    }

    /// The offer while it is on screen. It waits while the person is in the camera, where it would shrink
    /// the picture they take or edit, and comes when they go to another tab.
    var notificationCard: RootPairingPermissionPrimerCoordinator.Primer? {
        viewModel.selectedMainTab == .camera ? nil : notificationOffer
    }

    var pairingPermissionPrimerBinding: Binding<RootPairingPermissionPrimerCoordinator.Primer?> {
        Binding(
            get: {
                let primer = permissionPrimerCoordinator.presentedPrimer
                return notificationOffer != nil || primer?.isFirstDayEnding == true ? nil : primer
            },
            set: { primer in
                // The sheets disable swipe-to-dismiss, so this only runs when the
                // system closes one. Nothing is recorded; the primer stays eligible.
                if primer == nil, notificationOffer == nil,
                   permissionPrimerCoordinator.presentedPrimer?.isFirstDayEnding != true {
                    permissionPrimerCoordinator.dismiss()
                }
            }
        )
    }

    /// The first question both have answered, over the whole app. It fades itself in and out.
    func presentingFirstDayEnding(on content: some View) -> some View {
        let ending = permissionPrimerCoordinator.presentedPrimer.flatMap { $0.isFirstDayEnding ? $0 : nil }
        return content
            .fullScreenCover(item: Binding(
                get: { ending },
                // Runs only when the system closes the cover.
                set: { if $0 == nil { finishFirstDayEnding(savedQuestionTime: false, recordsDecline: false) } }
            )) { primer in
                firstDayEnding(asksQuestionTime: primer == .firstDayEndingQuestionTime)
                    .onAppear {
                        guard let coupleID = permissionPrimerCoordinator.presentedIdentity?.coupleID else { return }
                        viewModel.pairingCelebrationStore.markFirstFlowerSeen(forCoupleID: coupleID)
                    }
                    .presentationBackground(.clear)
            }
            .transaction(value: ending) { $0.disablesAnimations = true }
    }

    private func finishFirstDayEnding(savedQuestionTime: Bool, recordsDecline: Bool = true) {
        guard permissionPrimerCoordinator.presentedPrimer?.isFirstDayEnding == true else { return }
        if permissionPrimerCoordinator.endingClosesFirstDay { viewModel.selectMainTab(.us) }
        permissionPrimerCoordinator.finishFirstDayEnding(
            savedQuestionTime: savedQuestionTime, recordsDecline: recordsDecline)
    }

    @ViewBuilder
    func permissionPrimerSheet(_ primer: RootPairingPermissionPrimerCoordinator.Primer) -> some View {
        switch primer {
        case .location:
            LocationSharingPrimerView(
                partnerName: partnerNameForCopy,
                onShare: enableLocationSharing,
                onNotNow: dismissLocationSharingPrimer
            )
            .analyticsScreen("location_primer")
        case .notifications:
            PushPermissionPrimerView(
                ask: .afterSharing,
                partnerName: partnerNameForCopy,
                onEnable: enablePushNotifications,
                onNotNow: dismissPushPermissionPrimer
            )
            .analyticsScreen("push_primer")
        case .questionTime:
            questionTimePrimer
        case .firstDayEnding, .firstDayEndingQuestionTime:
            // `presentingFirstDayEnding(on:)` shows these over the whole app.
            EmptyView()
        case .notificationsWhileWaiting:
            PushPermissionPrimerView(
                ask: .whileWaitingForPartner,
                partnerName: partnerNameForCopy,
                onEnable: enablePushNotifications,
                onNotNow: dismissPushPermissionPrimer
            )
            .analyticsScreen("push_primer_waiting")
            // It counts once it is on screen, so it can never show twice.
            .onAppear { permissionPrimerCoordinator.markPushFinished() }
        }
    }

    private func enableLocationSharing() {
        permissionPrimerCoordinator.markLocationResponded(identity: locationIdentity)
        permissionPrimerCoordinator.dismiss()
        Task { @MainActor in
            await shareLocation()
        }
    }

    /// Turns sharing on, asking iOS for While Using first. Once that is
    /// allowed, the app asks whether Paeonia may also share while closed, after
    /// the map has flown in so the question does not cover it.
    /// A plain retry, with sharing and access already on, asks nothing.
    func shareLocation() async {
        let wasAlreadyAllowed = locationViewModel.sharingEnabled
            && locationViewModel.authorizationState == .authorized
        await locationViewModel.promptForCurrentLocation()
        guard !wasAlreadyAllowed,
              locationViewModel.sharingEnabled,
              locationViewModel.authorizationState == .authorized
        else {
            return
        }
        await waitForMapToLand()
        guard locationViewModel.sharingEnabled else { return }
        LocationUpdateController.shared.offerUpdatesWhileClosed()
    }

    /// Waits while the card still finds you, then for the map's flight in. The flight
    /// starts a moment after the map gets both places. With Reduce Motion there is none,
    /// so after a second it stops waiting.
    private func waitForMapToLand() async {
        let model = locationViewModel
        let findingYou: [CoupleMapState] = [.startingToShare, .locatingCurrent, .loading]
        for await state in Observations({ model.mapState }) where !findingYou.contains(state) {
            break
        }
        guard case .ready = model.mapState else { return }
        let flight = launchMapFlight
        let deadline = ContinuousClock.now + .seconds(1)
        while !flight.isPlaying, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard flight.isPlaying else { return }
        for await isPlaying in Observations({ flight.isPlaying }) where !isPlaying {
            break
        }
    }

    /// The app's own question about sharing while closed, for when iOS already
    /// allows Always and so asks nothing.
    func presentingWhileClosedQuestion(on content: some View) -> some View {
        @Bindable var updates = LocationUpdateController.shared
        return content.alert(
            Text(.locationWhileClosedQuestionTitle),
            isPresented: $updates.asksAboutUpdatesWhileClosed
        ) {
            Button {
                updates.setUpdatesWhileClosed(true)
            } label: {
                Text(.commonShare)
            }
            Button(role: .cancel) {} label: {
                Text(.locationPermissionPrimerNotNow)
            }
        } message: {
            Text(.settingsLocationWhileClosedSubtitle(partnerNameForCopy))
        }
    }

    private func dismissLocationSharingPrimer() {
        permissionPrimerCoordinator.markLocationResponded(identity: locationIdentity)
        permissionPrimerCoordinator.dismiss()
    }

    private func enablePushNotifications() {
        permissionPrimerCoordinator.dismiss()
        Task { @MainActor in
            let didSettleAuthorization = await pushAuthorization.requestAuthorizationIfNeeded()
            // Persist only after the call has reached and settled the system
            // authorization flow. If the app is terminated before then, the
            // primer remains eligible on the next launch instead of disappearing
            // forever while iOS is still `.notDetermined`.
            if didSettleAuthorization {
                permissionPrimerCoordinator.markPushFinished()
            }
        }
    }

    private var questionTimePrimer: some View {
        QuestionTimeStep(context: .paired, model: primerQuestionTimeModel) { minutes in
            finishQuestionTimePrimer(saved: minutes != nil)
        }
        .modifier(PrimerStepSheet(bannerCenter: bannerCenter))
        .analyticsScreen("question_time_primer")
    }

    private func firstDayEnding(asksQuestionTime: Bool) -> some View {
        FirstDayEndingView(
            asksQuestionTime: asksQuestionTime,
            questionTimeModel: primerQuestionTimeModel
        ) { saved in
            finishFirstDayEnding(savedQuestionTime: saved)
        }
        .modifier(PrimerStepSheet(bannerCenter: bannerCenter))
        .analyticsScreen("first_day_ending")
    }

    /// Saves with the root's push authorization and records in the store the
    /// coordinator reads.
    private var primerQuestionTimeModel: QuestionTimeModel {
        QuestionTimeModel(
            pushAuthorization: pushAuthorization,
            primerStore: permissionPrimerCoordinator.pushPrimerStore
        )
    }

    /// A saved time has already asked iOS for notifications and recorded the
    /// answer (`QuestionTimeModel.save`). "Not now" counts as "Not now" on the
    /// first notification ask.
    private func finishQuestionTimePrimer(saved: Bool) {
        if saved {
            permissionPrimerCoordinator.dismiss()
        } else {
            dismissPushPermissionPrimer()
        }
    }

    /// "Not now" on the first ask leaves one later ask. On that later ask it is final.
    private func dismissPushPermissionPrimer() {
        if permissionPrimerCoordinator.presentedPrimer == .notifications
            || permissionPrimerCoordinator.presentedPrimer == .questionTime {
            permissionPrimerCoordinator.markPushDeclined()
        } else {
            permissionPrimerCoordinator.markPushFinished()
        }
        permissionPrimerCoordinator.dismiss()
    }
}

/// An onboarding step shown as a primer sheet. A sheet draws over the root's banner,
/// so a failed save shows in the sheet.
private struct PrimerStepSheet: ViewModifier {
    let bannerCenter: PaeoniaBannerCenter

    func body(content: Content) -> some View {
        content
            .environment(bannerCenter)
            .paeoniaBanner(bannerCenter)
            .preferredColorScheme(.dark)
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
            .interactiveDismissDisabled()
    }
}
