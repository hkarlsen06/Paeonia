#if DEBUG
  import Foundation

  extension RootView {
    var localPartnerCheck: DeveloperEncryptionFixture? {
      guard !allowsSystemIntegrations, viewModel.authService is DeveloperLocalFlowAuthService,
        DeveloperLocalFlowCelebrationStore.needsPartnerCheck, viewModel.state == .paired,
        viewModel.currentActiveCoupleID == DeveloperScenarioFixture.coupleID
      else { return nil }
      return viewModel.route.accessResolution?.acceptedInvite == true
        ? .verifying(DeveloperEncryptionFixture.partner) : .verifying()
    }
  }

  @MainActor
  final class DeveloperLocalFlowCelebrationStore: PairingCelebrationStoring {
    static let needsPartnerCheck = ProcessInfo.processInfo.arguments.contains("-paeonia-scenario-pending-check")
    private var seenCoupleIDs = Set<UUID>()

    /// With `firstSteps`, the couple starts in the tabs, past the celebration and the first
    /// day, with that saved "Things to try together" card. The local flow has no games or
    /// topics to read, so those two rows fail to load and show as not done unless `firstSteps`
    /// has them ticked. With `awaitsFirstFlower`, the couple has not opened its first answers yet.
    /// With `hasDeferredGift`, the person still means to reply to the partner's first drawing.
    init(firstSteps: HomeFirstStepsProgress? = nil, awaitsFirstFlower: Bool = false, hasDeferredGift: Bool = false) {
      guard let firstSteps, !Self.needsPartnerCheck else { return }
      // Exercise the inviter's Continue with the same locally available checklist rows.
      if !ProcessInfo.processInfo.arguments.contains("-paeonia-scenario-new-inviter") {
        seenCoupleIDs.insert(DeveloperScenarioFixture.coupleID)
        progressByCoupleID[DeveloperScenarioFixture.coupleID] = PostPairingProgress(
          isFinished: true, deferredGiftRevisionID: hasDeferredGift ? UUID() : nil,
          awaitsFirstFlower: awaitsFirstFlower)
      }
      firstStepsByCoupleID[DeveloperScenarioFixture.coupleID] = firstSteps
    }

    func hasSeenCelebration(forCoupleID coupleID: UUID) -> Bool { seenCoupleIDs.contains(coupleID) }
    func markCelebrationSeen(forCoupleID coupleID: UUID) { seenCoupleIDs.insert(coupleID) }
    private var seenReunions = Set<ReunionCelebration>()
    func hasSeenReunionCelebration(_ reunion: ReunionCelebration) -> Bool { seenReunions.contains(reunion) }
    func markReunionCelebrationSeen(_ reunion: ReunionCelebration) { seenReunions.insert(reunion) }
    private var progressByCoupleID: [UUID: PostPairingProgress] = [:]
    func postPairingProgress(forCoupleID coupleID: UUID) -> PostPairingProgress? { progressByCoupleID[coupleID] }
    func savePostPairingProgress(_ progress: PostPairingProgress, forCoupleID coupleID: UUID) {
      progressByCoupleID[coupleID] = progress
    }
    private var firstStepsByCoupleID: [UUID: HomeFirstStepsProgress] = [:]
    func homeFirstSteps(forCoupleID coupleID: UUID) -> HomeFirstStepsProgress {
      firstStepsByCoupleID[coupleID] ?? HomeFirstStepsProgress()
    }
    func saveHomeFirstSteps(_ progress: HomeFirstStepsProgress, forCoupleID coupleID: UUID) {
      firstStepsByCoupleID[coupleID] = progress
    }
  }
#endif
