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
            .onChange(of: waitingLetterCircumstances, initial: true) { _, circumstances in
                waitingLetter?.follow(circumstances)
            }
            .task(id: waitingLetterDelivery) {
                if waitingLetterDelivery != nil { await waitingLetter?.deliver() }
            }
            // Locked keys, a sign-out or an ended relationship take the give screen away.
            .onChange(of: mayGiveWaitingLetter) { _, mayGive in
                if !mayGive { waitingLetter?.isGiving = false }
            }
            .fullScreenCover(isPresented: givingWaitingLetter, onDismiss: goOnToUs) {
                if let waitingLetter, let name = viewModel.currentPartnerDisplayName {
                    WaitingLetterGivingView(
                        letter: waitingLetter,
                        partner: .init(name: name, photoAssetID: viewModel.currentPartnerProfilePhotoAssetID),
                        followsCelebration: celebrationOpensUs,
                        onLeft: { await viewModel.refreshAfterPairingChange() },
                        onGoingToUs: bringUsBehindGiveScreen,
                        onClose: { waitingLetter.isGiving = false }
                    )
                    .environment(bannerCenter)
                    .paeoniaBanner(bannerCenter)
                    .preferredColorScheme(.dark)
                }
            }
    }

    /// The person who started the couple sees who joined before their letter goes anywhere. It
    /// comes between the celebration and Us, once. Later the card on Us opens the same screen.
    func asksAboutWaitingLetter() -> Bool {
        celebrationOpensUs && mayGiveWaitingLetter && waitingLetter?.askAfterCelebration() == true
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

    private var waitingLetterCircumstances: WaitingLetterModel.Circumstances {
        .init(
            owner: viewModel.currentSession.flatMap { UUID(uuidString: $0.id) },
            couple: viewModel.keyedCoupleID,
            ended: viewModel.route.accessResolution?.snapshot.relationshipState.flatMap {
                $0.isActiveRelationship ? nil : .init(couple: $0.coupleID, date: $0.endedAt)
            },
            isKnown: viewModel.route.accessResolution != nil,
            isActive: scenePhase == .active
        )
    }

    /// The phones are verified with each other, and this person can see who the partner is.
    private var mayGiveWaitingLetter: Bool {
        viewModel.state == .paired && mayPresentProtectedContent
            && viewModel.currentPartnerDisplayName?.trimmedNonEmpty != nil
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
