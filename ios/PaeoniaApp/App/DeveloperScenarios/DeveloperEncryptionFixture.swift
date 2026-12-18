#if DEBUG
  import Foundation
  import Synchronization

  /// Only presentation state lives here. Resetting the scenario drops it, including any approvals.
  nonisolated struct DeveloperEncryptionFixture {
    static let pair = checkedPair(own: alex, peer: robin)
    static let partner = checkedPair(own: robin, peer: alex)

    private let comparison: EncryptionAccessState.CheckedPair?
    var acceptedInvite: Bool { comparison == Self.partner }
    private var saveFailure: EncryptionAccessIssue?
    let offline: Bool
    private(set) var state: EncryptionAccessState
    private(set) var deviceChange: EncryptionDeviceChange?

    init(
      _ phase: EncryptionAccessState.Phase,
      comparison: EncryptionAccessState.CheckedPair? = Self.pair,
      change: EncryptionAccessState.Change? = nil, requests: [RecoveryScope] = [], offline: Bool = false,
      missingHistory: Bool = false, saveFailure: EncryptionAccessIssue? = nil
    ) {
      self.comparison = comparison
      self.offline = offline
      self.saveFailure = saveFailure
      let now = DeveloperScenarioFixture.now
      state = EncryptionAccessState(
        phase: phase,
        devices: [
          .init(id: UUID(uuidString: "11111111-1111-4111-8111-111111F3A71B") ?? UUID(), current: true, added: now),
          .init(id: UUID(uuidString: "22222222-2222-4222-8222-2222227B19AE") ?? UUID(), current: false, added: now),
        ],
        requests: requests.map { .init(id: UUID(), scope: $0, expires: .now.addingTimeInterval(600)) },
        checkedPair: phase == .ready ? comparison : nil,
        change: change,
        canAskForEarlierHistory: missingHistory,
        cloudRecoveryEnabled: comparison != nil
      )
      updateComparison()
    }

    private mutating func updateComparison() {
      switch state.phase {
      case .verify, .awaitingConfirmation: state.comparison = comparison?.comparison
      default: state.comparison = nil
      }
      state.verificationScope = state.comparison?.scope
    }

    static func connecting(_ sender: Bool) -> Self {
      var value = Self(.awaitingConfirmation(code: pair.display))
      value.state.automaticCheck = .invitation
      value.state.waitingForInviteProposal = sender
      return value
    }

    /// Where Lost a device? leaves a pair that was checked before.
    static func signedOutOthers() -> Self {
      var value = Self(.awaitingConfirmation(code: pair.display))
      value.state.automaticCheck = .continuity
      value.state.change = .own
      return value
    }

    static func newPartnerCode() -> Self {
      var value = verifying(change: .partner)
      value.state.needsOnlyTheirCode = true
      return value
    }

    static func verifying(
      _ pair: EncryptionAccessState.CheckedPair = Self.pair, change: EncryptionAccessState.Change? = nil
    ) -> Self {
      Self(.verify(code: pair.display), comparison: pair, change: change)
    }

    @MainActor static func unconfirmedReview() -> EncryptionUnconfirmedReview {
      let owner = EncryptionIdentity(
        userID: DeveloperScenarioFixture.currentUserID, deviceID: UUID(),
        coupleID: DeveloperScenarioFixture.coupleID, partnerID: DeveloperScenarioFixture.partnerUserID,
        epochID: UUID()
      )
      let now = DeveloperScenarioFixture.now
      let copies = Mutex([
        UnconfirmedDelivery(
          id: UUID(), kind: .upsertMemoryNote, createdAt: now.addingTimeInterval(-7_200),
          writing: "Søndagen vi tok den siste båten hjem."
        ),
        UnconfirmedDelivery(id: UUID(), kind: .sendThreadMessage, createdAt: now.addingTimeInterval(-600)),
      ])
      let service = UnconfirmedDeliveries(
        list: { identity in
          guard identity == owner else { throw ContentProtectionError.revoked }
          return copies.withLock { $0 }
        },
        remove: { identity, item in
          guard identity == owner else { throw ContentProtectionError.revoked }
          copies.withLock { $0.removeAll { $0 == item } }
        }
      )
      return EncryptionUnconfirmedReview(service: service) { owner }
    }

    /// The other device or the partner said no to this device's request.
    static func declined(_ scope: RecoveryScope) -> Self {
      var value = Self(.recovery(partnerAvailable: true))
      value.state.declinedRequest = scope
      return value
    }

    static func request(_ scope: RecoveryScope, expired: Bool = false) -> EncryptionAccessState.Phase {
      .request(code: transferCode(scope), expires: .now.addingTimeInterval(expired ? -60 : 600), scope: scope)
    }

    private static func transferCode(_ scope: RecoveryScope) -> String {
      VerificationCode.display("scenario-\(scope.rawValue)")
    }

    mutating func perform(_ action: EncryptionAction) -> EncryptionAccessIssue? {
      defer { updateComparison() }
      switch action {
      case .refresh, .create, .cancelRequest:
        return advanceGate()
      case .repair:
        unlock()
      case .request(let scope):
        state.declinedRequest = nil
        state.phase = Self.request(scope)
      case .approve(let id, let code):
        return approve(id, code: code)
      case .decline(let id):
        state.requests.removeAll { $0.id == id }
      case .verify, .confirmPartner:
        return confirmPartner(action)
      case .rotate, .renewDevices, .recoverEarlier, .startOver, .replaceDuringRepair:
        return replaceKey(action)
      case .enableCloudRecovery(let device):
        return saveKey(on: device)
      }
      return nil
    }

    private mutating func confirmPartner(_ action: EncryptionAction) -> EncryptionAccessIssue? {
      if case .verify(let code) = action { return verify(code) }
      guard case .confirmPartner(let confirmation) = action, let comparison else { return .wrongCode }
      state.scannedHere = confirmation.expiration != nil
      return verify(comparison == Self.pair ? Self.partner.display : Self.pair.display)
    }

    private mutating func saveKey(on device: UUID) -> EncryptionAccessIssue? {
      guard state.devices.contains(where: { $0.current && $0.id == device }) else { return .unavailable }
      if let saveFailure {
        self.saveFailure = nil
        state.cloudSaveUnconfirmed = saveFailure == .cloudUnconfirmed
        return saveFailure
      }
      state.cloudSaveUnconfirmed = false
      state.cloudRecoveryEnabled = true
      state.rotationRecovery = nil
      return nil
    }

    mutating func deferCloudRecovery(for device: UUID) {
      state.deferCloudRecovery(for: device)
    }

    private mutating func advanceGate() -> EncryptionAccessIssue? {
      guard !offline else { return .offline }
      switch state.phase {
      case .awaitingConfirmation where state.automaticCheck != nil:
        unlock()
      case .setup: state.phase = .waitingForPartner
      case let .request(_, _, scope):
        state.phase = scope == .history ? .ready : .recovery(partnerAvailable: comparison != nil)
      case .unavailable: state.phase = .setup
      case .waitingForPartner: state.phase = .verify(code: Self.pair.display)
      case .recovery: unlock()
      default: break
      }
      return nil
    }

    private mutating func verify(_ code: String) -> EncryptionAccessIssue? {
      guard let comparison, comparison.matches(code) else { return .wrongCode }
      if state.change == nil {
        state.phase = .awaitingConfirmation(code: comparison.display)
      } else {
        unlock()
      }
      return nil
    }

    private mutating func replaceKey(_ action: EncryptionAction) -> EncryptionAccessIssue? {
      guard !offline else { return .offline }
      let rotating = switch action {
      case .rotate, .renewDevices: true
      case .recoverEarlier(let offer): offer.method == .combine
      default: false
      }
      let device = UUID()
      state.devices = [.init(id: device, current: true, added: DeveloperScenarioFixture.now)]
      state.rotationRecovery = rotating ? .offer(device) : nil
      deviceChange = EncryptionDeviceChange(EncryptionActivity(action, userInitiated: true), state: state)
      state.requests = []
      state.cloudRecoveryEnabled = false
      if let comparison {
        let direct = state.checkedPair != nil && rotating
        state.change = .own
        state.checkedPair = nil
        if direct {
          state.automaticCheck = .continuity
          state.phase = .awaitingConfirmation(code: comparison.display)
        } else {
          state.phase = .verify(code: comparison.display)
        }
      } else {
        unlock()
      }
      return nil
    }

    private mutating func unlock() {
      state.phase = .ready
      if let method = state.automaticCheck {
        state.checkedPair = Self.checkedPair(own: Self.alex, peer: Self.robin, method: method)
      } else {
        state.checkedPair = comparison
      }
      state.automaticCheck = nil
      state.waitingForInviteProposal = false
      state.needsOnlyTheirCode = false
    }

    private mutating func approve(_ id: UUID, code: String) -> EncryptionAccessIssue? {
      guard let request = state.requests.first(where: { $0.id == id }), request.expires > .now else {
        state.requests.removeAll { $0.id == id }
        return .expired
      }
      guard (try? VerificationCode.check(code, expected: Self.transferCode(request.scope))) != nil else {
        return .wrongCode
      }
      state.requests.removeAll { $0.id == id }
      if request.scope == .personal {
        state.devices.append(.init(id: id, current: false, added: DeveloperScenarioFixture.now))
      }
      return nil
    }
  }

  private nonisolated extension DeveloperEncryptionFixture {
    // Fixed public P-256 points only. Neither phone has any private key material.
    static let alex = account(
      DeveloperScenarioFixture.currentUserID, archive: "44444444-4444-4444-4444-444444444444",
      signing: "BNj59/Pk7XIO3yt2xXPzhwgf0RCxHxTMwXSgnxN3AMR4fIbCASvC4wkGtAC21+t0XB4MXr4foWlW+pXWUelNyow=",
      agreement: "BI6FLtIhYvBr9wKW5aYlydWNYrvLbyY2IbTwVwFr/4kjGSjvdUSNbUk2MK6FLDYS9PU8zKMnqNnWDUxKk9Bhwu8="
    )
    static let robin = account(
      DeveloperScenarioFixture.partnerUserID, archive: "55555555-5555-5555-5555-555555555555",
      signing: "BFARM8JOVBZlQQeWq0Jjo34Attm06frRMpk/UG03VwHEIbyuPkiSYxtR/VYFeyzrBTM8kNVzzyqrQMNuP3dP/5w=",
      agreement: "BLTW0W8VdZLcX823CIkK1YRLddlvRDcpy77ccj1/gLJBIc8W3Awg0kTo58GZN/VrJlQUQ0AuBhvdzuUxBkdBxKA="
    )

    static func account(_ user: UUID, archive: String, signing: String, agreement: String) -> EncryptionAccount {
      guard let archiveID = UUID(uuidString: archive), let signingKey = Data(base64Encoded: signing),
        let agreementKey = Data(base64Encoded: agreement)
      else { preconditionFailure("Invalid encryption scenario account") }
      return EncryptionAccount(
        userID: user, archiveID: archiveID, generation: 1, predecessor: "-",
        signingKey: signingKey, agreementKey: agreementKey
      )
    }

    static func checkedPair(
      own: EncryptionAccount, peer: EncryptionAccount, method: EncryptionAccessState.AutomaticCheck? = nil
    ) -> EncryptionAccessState.CheckedPair {
      let pair = VerifiedPair(coupleID: DeveloperScenarioFixture.coupleID, own: own, peer: peer, epochs: [])
      guard let check = try? EncryptionAccessState.CheckedPair(pair, method: method) else {
        preconditionFailure("Invalid encryption scenario pair")
      }
      return check
    }
  }
#endif
