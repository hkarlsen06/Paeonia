#if DEBUG
  import SwiftUI

  /// The partner joins while this person's invitation is open, in `local-flow-pairing` with
  /// `-paeonia-scenario-partner-joins <seconds>`. The phones agree on their keys for that long,
  /// so a short value shows the pairing as two unlocked phones on a fast network make it, and
  /// 0 goes from the invitation to the celebration. The partner joins four seconds in, or
  /// `-paeonia-scenario-partner-joins-after <seconds>`. With `letter` instead of a number they join
  /// four seconds after a sentence went into the letter. Add `-paeonia-scenario-pending-check` for
  /// a typed code, whose check waits until after the celebration.
  @MainActor @Observable
  final class DeveloperPartnerJoin {
    static let shared = DeveloperPartnerJoin()
    @ObservationIgnored let keyCheck = UserDefaults.standard.string(forKey: "paeonia-scenario-partner-joins")
      .flatMap(Double.init).map { Duration.seconds($0) }
    private(set) var isCheckingKeys = false

    func run(_ dependencies: RootFeatureDependencies, _ join: () async -> Void) async {
      guard let keyCheck else { return }
      let letter = dependencies.waitingLetterModel
      do {
        let after = UserDefaults.standard.string(forKey: "paeonia-scenario-partner-joins-after")
        while after == "letter", letter?.sentenceCount == 0 { try await Task.sleep(for: .milliseconds(200)) }
        try await Task.sleep(for: .seconds(after.flatMap(Double.init) ?? 4))
        isCheckingKeys = keyCheck > .zero
        try await Task.sleep(for: keyCheck)
      } catch { return }
      await join()
      isCheckingKeys = false
    }

    /// What the server says about a new couple. Us hides both portraits until it has answered.
    static var nobodySharesLocation: LocationVisibilitySnapshot {
      LocationVisibilitySnapshot(
        ownerUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID,
        viewerUserID: DeveloperScenarioFixture.currentUserID, partnerUserID: DeveloperScenarioFixture.partnerUserID,
        visibilityState: .notSharing, viewerSharingEnabled: false, partnerSharingEnabled: false,
        partnerLocation: nil, partnerLocationIsStale: false, updatedAt: .now, refreshedAt: .now
      )
    }

    func handoff(atInvitation: Bool) -> RootPairingHandoff? {
      guard keyCheck != nil else { return nil }
      let session = DeveloperScenarioFixture.currentUserID
      if isCheckingKeys { return .connecting(session, .access) }
      return atInvitation ? .invitation(session) : .idle
    }
  }
#endif
