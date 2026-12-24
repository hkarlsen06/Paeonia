import Foundation
import Testing
@testable import PaeoniaApp

/// Where Us opens after the celebration. The root decides it while the celebration is still up,
/// and a letter can be on the server and off the phone before the give screen has faded.
extension WaitingLetterTests {
    @Test func aCoupleWithALetterLandsOnThePartnerUntilTheLetterIsLongGone() async {
        let server = Server()
        let model = written(server)
        #expect(!model.isForCouple)

        // Us is made ready behind the celebration, and asking then doesn't use up the give screen.
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.isForCouple)
        #expect(model.askAfterCelebration())

        #expect(model.give())
        #expect(model.isForCouple)
        await model.deliver()
        #expect(model.letter == nil)
        #expect(model.isForCouple)

        model.follow(.init(owner: owner, couple: UUID()))
        #expect(!model.isForCouple)
    }

    /// The partner's name came after the celebration, so the card on Us says that they are here.
    @Test func aPartnerWhoseNameCameLateIsGreetedOnce() async {
        let model = written()
        #expect(!model.greetsPartner)
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.greetsPartner)
        model.meetPartner()
        #expect(!model.greetsPartner)

        // Neither another launch nor the next day says it again.
        let relaunched = self.model()
        relaunched.follow(.init(owner: owner, couple: couple))
        #expect(!relaunched.greetsPartner)
        #expect(relaunched.coupleToGive == couple)

        // The wrong person joined, and then the right one.
        #expect(await !relaunched.leaveWrongPerson())
        relaunched.follow(.init(owner: owner, couple: UUID()))
        #expect(relaunched.greetsPartner)
    }

    @Test func theGiveScreenAfterTheCelebrationIsTheGreeting() {
        let model = written()
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.askAfterCelebration())
        #expect(!model.greetsPartner)
        #expect(model.coupleToGive == couple)
    }

    @Test func aPartnerIsNotGreetedDaysLater() {
        written().follow(.init(owner: owner, couple: couple))
        let later = model(now: started.addingTimeInterval(3 * 86_400))
        later.follow(.init(owner: owner, couple: couple))
        #expect(!later.greetsPartner)
        #expect(later.coupleToGive == couple)
    }

    @Test func aCoupleWithoutALetterLandsOnTheThingsToTry() {
        let model = model()
        model.follow(.init(owner: owner))
        // They chose another beginning on the paper and didn't write a word.
        model.offerAnotherStart()
        model.follow(.init(owner: owner, couple: couple))
        #expect(!model.isForCouple)
        #expect(!model.askAfterCelebration())
    }

    /// Continue before the phones have checked each other's keys. Us opens only after the check.
    @Test func thePlaceOnUsIsKeptUntilTheKeysAreChecked() throws {
        let defaults = try #require(UserDefaults(suiteName: "waiting-letter-landing"))
        let coordinator = RootPairingPermissionPrimerCoordinator(
            pushPrimerStore: UserDefaultsPushPermissionPrimerStore(defaults: defaults),
            locationPrimerStore: UserDefaultsLocationSharingPrimerStore(defaults: defaults)
        )
        coordinator.spotlightFirstSteps(afterCheckFor: couple, place: .partner)
        #expect(coordinator.firstStepsSpotlight == nil)
        coordinator.resumeFirstSteps(for: couple)
        #expect(coordinator.firstStepsSpotlight?.place == .partner)

        coordinator.spotlightFirstSteps(afterCheckFor: couple)
        coordinator.resumeFirstSteps(for: couple)
        #expect(coordinator.firstStepsSpotlight?.place == .thingsToTry)
    }
}
