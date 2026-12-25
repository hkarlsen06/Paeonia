import SwiftUI

/// The way of the letter someone wrote while their partner was invited (`WaitingLetterModel`):
/// it follows the couple, its author sees who joined before anything is sent, and a given letter
/// goes out while the couple's keys are open.
extension RootView {
    static func waitingLetter(_ dependencies: RootFeatureDependencies?, isLive: Bool) -> WaitingLetterModel? {
        dependencies?.waitingLetterModel ?? (isLive ? WaitingLetterModel() : nil)
    }

    func followingWaitingLetter(on content: some View) -> some View {
        content
            .environment(waitingLetter)
            .onChange(of: viewModel.waitingLetterCircumstances(in: scenePhase), initial: true) { _, circumstances in
                waitingLetter?.follow(circumstances)
            }
            .task(id: waitingLetterDelivery) {
                if waitingLetterDelivery != nil { await waitingLetter?.deliver() }
            }
            // Whatever takes Us away takes the give screen too: locked keys, a sign-out or an ended
            // relationship.
            .onChange(of: waitingLetter?.isGiving == true && !mayOpenWaitingLetter) { _, mustClose in
                if mustClose { waitingLetter?.isGiving = false }
            }
            .fullScreenCover(isPresented: givingWaitingLetter, onDismiss: goOnToUs) {
                if let waitingLetter {
                    WaitingLetterGivingView(
                        letter: waitingLetter,
                        partner: waitingLetterPartner,
                        followsCelebration: celebrationOpensUs,
                        onLeft: { await viewModel.refreshAfterPairingChange() },
                        onGoingToUs: bringUsBehindGiveScreen,
                        onClose: { waitingLetter.isGiving = false }
                    )
                    .preferredColorScheme(.dark)
                }
            }
    }

    /// Who joined, by the name their own phone shared. This person can set a nickname before that name
    /// comes, and anyone with the code can join, so a nickname never stands for it here.
    var waitingLetterPartner: WaitingLetterGivingView.Partner {
        .init(
            name: viewModel.currentPartnerName?.sharedName,
            photoAssetID: viewModel.currentPartnerProfilePhotoAssetID
        )
    }

    /// The person who started the couple sees who joined before their letter goes anywhere. It
    /// comes between the celebration and Us, once, if the partner's name is here by then. Later the
    /// card on Us opens the same screen, with or without a name.
    func asksAboutWaitingLetter() -> Bool {
        celebrationOpensUs && mayOpenWaitingLetter && waitingLetterPartner.name != nil
            && waitingLetter?.askAfterCelebration() == true
    }

    private var givingWaitingLetter: Binding<Bool> {
        Binding { waitingLetter?.isGiving == true } set: { waitingLetter?.isGiving = $0 }
    }

    /// Takes the celebration down while the give screen still covers it, and returns once Us stands
    /// there instead.
    private func bringUsBehindGiveScreen() async {
        guard celebrationOpensUs else { return }
        prepareUs()
        openUsFromCelebration()
        for await isArriving in Observations({ usArrival.isActive }) where !isArriving { return }
    }

    /// The give screen closed by itself, as when the keys locked. The celebration goes on from there.
    private func goOnToUs() {
        if celebrationOpensUs { dismissPairingCelebration() }
    }

    private var mayOpenWaitingLetter: Bool {
        viewModel.mayOpenWaitingLetter(keysAreOpen: mayPresentProtectedContent, access: .shared)
    }

    private struct Delivery: Hashable {
        let send: UUID
        let request: Int
    }

    private var waitingLetterDelivery: Delivery? {
        guard let waitingLetter, let given = waitingLetter.given, given.couple == viewModel.keyedCoupleID,
              viewModel.state == .paired, mayPresentProtectedContent, scenePhase != .background else { return nil }
        return Delivery(send: given.send.id, request: waitingLetter.sendRequests)
    }
}

extension RootViewModel {
    func waitingLetterCircumstances(in scenePhase: ScenePhase) -> WaitingLetterModel.Circumstances {
        .init(
            owner: currentSession.flatMap { UUID(uuidString: $0.id) },
            couple: keyedCoupleID,
            ended: route.accessResolution?.snapshot.relationshipState.flatMap {
                $0.isActiveRelationship ? nil : .init(couple: $0.coupleID, date: $0.endedAt)
            },
            isKnown: route.accessResolution != nil && !routePredatesCouple,
            isActive: scenePhase == .active,
            isInBackground: scenePhase == .background
        )
    }

    /// The phones are verified with each other, so the letter opens wherever Us does. Without a
    /// connection that is what this phone has saved, and a letter given there waits for open keys
    /// before it is sent. The screen itself waits for the partner's name before it gives.
    func mayOpenWaitingLetter(keysAreOpen: Bool, access: EncryptionAccess) -> Bool {
        state == .paired && (keysAreOpen || access.canReadOffline(offlineMembership))
    }
}
