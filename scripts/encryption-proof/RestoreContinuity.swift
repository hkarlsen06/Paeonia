import Foundation

extension Proof {
    /// Each phase has its own process. The service must retain the same
    /// unaccepted proposal across a lost response, recheck and snapshot rewind.
    static func checkProposal(_ stage: String, _ alice: Phone, _ bob: Phone) async throws {
        if stage == "restore-unaccepted" {
            guard case .awaitingConfirmation = try await alice.update(),
                  try alice.client.encryption.requireIdentity().epochID == nil else {
                throw Failure(check: "rewind approved an unaccepted proposal")
            }
            return
        }
        guard case .verify(let code) = try await bob.update() else { throw Failure(check: "peer code before acceptance") }
        if stage == "restore-drop-proposal" {
            await alice.replies.dropNextCompletion()
            do {
                try await alice.update(.verify(code: code))
                throw Failure(check: "proposal reply delivered")
            } catch is ProofReplies.LostReply {}
            return
        }
        guard case .awaitingConfirmation = try await alice.update(.verify(code: code)),
              try alice.client.encryption.requireIdentity().epochID == nil else {
            throw Failure(check: "missing pending proposal after reply loss")
        }
    }

    /// Simulate the second installation receiving synchronized rollback
    /// evidence but never the device-only recovery secret after a removal.
    static func checkKeylessRepair(_ config: Run, _ alice: Phone, _ bob: Phone) async throws {
        if config.stage == "restore-drop-rotation" {
            try await pair(alice, bob)
            await alice.replies.dropNextCompletion()
            do {
                try await alice.update(.rotate)
                throw Failure(check: "rotation reply delivered")
            } catch is ProofReplies.LostReply {}
            return
        }
        if config.stage == "restore-refresh-owner" {
            let resumed = try await alice.resolve()
            guard case .awaitingConfirmation = resumed.state.phase,
                  resumed.state.automaticCheck == .continuity, resumed.session?.identity.epochID == nil
            else { throw Failure(check: "owner after interrupted rotation") }
            return
        }
        let tablet = try Phone(config.alice, config, "keyless")
        let initial = try await tablet.coordinator.resolve()
        guard case .missingRepairKey(let offer) = initial.state.phase, initial.session == nil,
              try await tablet.update(.startOver) == initial.state.phase else {
            throw Failure(check: "older installation cannot resume or skip repair")
        }
        let stale = EncryptionAccessState.Repair(previous: "-", latest: offer.latest)
        do {
            try await tablet.update(.replaceDuringRepair(stale))
            throw Failure(check: "unrelated repair accepted")
        } catch ContentProtectionError.staleRevision {}
        let before = try await tablet.coordinator.fetch()
        let result = try await tablet.coordinator.resolve(.replaceDuringRepair(offer))
        let after = try await tablet.coordinator.fetch()
        guard case .verify = result.state.phase, let session = result.session,
              session.identity.epochID == nil, session.archives.count == 1,
              after.account.accounts.count == before.account.accounts.count + 2,
              after.account.devices.filter({ $0.revokedAt == nil }).map(\.id) == [session.identity.deviceID] else {
            throw Failure(check: "only the explicitly approved replacement can be current")
        }
        try await pair(tablet, bob)
        let page: Stories = try await tablet.client.query("stories:get_stories")
        try require(!page.stories.isEmpty && page.stories.allSatisfy { $0.caption == nil && $0.accessibilityText == nil },
                    "fresh account obtained earlier content")
        print("Independent phone confirmed the missing-key reset and received no earlier history")
    }
}
