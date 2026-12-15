import Foundation

extension Proof {
    /// The snapshots stay in a disposable deployment. The independent client
    /// stores survive between invocations, as a Keychain would during a restore.
    static func rehearseRestore(_ config: Run, _ alice: Phone, _ bob: Phone) async throws {
        switch config.stage {
        case "restore-drop-proposal", "restore-repeat-proposal", "restore-unaccepted":
            return try await checkProposal(config.stage, alice, bob)
        case "restore-drop-rotation", "restore-refresh-owner", "restore-keyless":
            return try await checkKeylessRepair(config, alice, bob)
        default: break
        }
        guard let marker = config.marker, let jpeg = config.frame else { throw Failure(check: "restore input") }
        switch config.stage {
        case "restore-second-rotation":
            try await pair(alice, bob)
            try await rotateSigner(alice, partner: bob)
            try await alice.saveCurrentKey()
            return
        case "restore-enroll-rotate":
            let extraOwner = try Phone(config.alice, config, "other-owner")
            let extraPartner = try Phone(config.bob, config, "other-partner")
            try await pair(extraOwner, extraPartner)
            // Enrolled with synced keys, this phone never signed the prior agreement itself.
            guard case .verify = try await extraOwner.update(.rotate) else {
                throw Failure(check: "secondary installation rotation")
            }
            try await pair(extraOwner, extraPartner)
            try await extraOwner.saveCurrentKey()
            return
        case "restore-start-over":
            try await pair(alice, bob)
            let id = UUID()
            let fresh = try Phone(config.alice, config, "first", store: id)
            guard case .recovery = try await fresh.update(), case .verify = try await fresh.update(.startOver) else {
                throw Failure(check: "explicit reset on a phone with no keys")
            }
            try await pair(fresh, bob)
            try Data(id.encryptionID.utf8).write(
                to: config.home.appending(path: config.alice.id.encryptionID).appending(path: "current"), options: .atomic
            )
            return
        case "restore-remove-note":
            try require(try await alice.update() == .ready, "author before deletion")
            try require(try await bob.update() == .ready, "recipient before deletion")
            let sender = LiveStoriesGateway(client: alice.client)
            let result = try await sender.setNote(nil, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1))
            let after: Stories = try await bob.client.query("stories:get_stories")
            try require(result == nil && !after.notes.contains { $0.userID == config.alice.id }, "note deletion")
            return
        case "restore-export":
            // A clean local installation has to enroll again before it can export.
            let new = try Phone(config.alice, config, UUID().encryptionID)
            try require(try await new.update() == .ready, "new owner installation")
            print("Independent installation approved for export after directory repair")
            try await ExportProof.run(client: new.client, marker: marker)
            return
        case "restore-check-shared":
            try require(try await bob.update() == .ready, "approved partner before rewind")
            try await checkPhoto(bob, history: bob.client.query("stories:get_stories"),
                                 marker: marker, author: config.alice.id, jpeg: jpeg)
            print("Recipient opened the shared photo and its independently released description")
            return
        case "restore-released":
            try await confirmRepair(bob)
        case "restore-secondary":
            let otherOwner = try Phone(config.alice, config, "other-owner")
            try await confirmRepair(otherOwner)
            let directory = try await otherOwner.coordinator.fetch()
            guard let source = try directory.activePair().active?.acceptanceEvidence,
                  source.userID == config.bob.id, directory.partner?.devices.contains(where: { $0.id == source.id }) == false,
                  directory.account.devices.filter({ $0.revokedAt != nil }).count >= 2 else {
                throw Failure(check: "restored agreement activated a missing phone")
            }
            print("Both missing certificates verified, neither became an active installation")
        case "restore-multiple", "restore-reset":
            try await confirmRepair(alice)
        case "restore": break
        default: throw Failure(check: "unknown restore scenario")
        }
        // The signed predecessor chain must already be pinned. No new
        // comparisons, creation or approvals are allowed after the rewind.
        try require(try await alice.update() == .ready, "exact owner repair")
        try require(try await bob.update() == .ready, "exact peer repair")
        var page: Stories = try await bob.client.query("stories:get_stories")
        try require(page.notes.contains { $0.text == marker }, "restored note")
        if config.stage == "restore-released" {
            try require(page.stories.contains { $0.caption == marker && $0.accessibilityText == nil },
                        "shared content survived, missing approval was not replayed")
            guard case .request(let code, _, .history) = try await bob.update(.request(.history)),
                  let request = try await alice.coordinator.resolve().state.requests.first(where: { $0.scope == .history })
            else { throw Failure(check: "fresh history approval") }
            try await alice.update(.approve(request: request.id, code: code))
            try require(try await bob.update() == .ready, "renewed approval")
            page = try await bob.client.query("stories:get_stories")
            print("Independent reapproval replaced only missing released-history access")
        }
        try await checkPhoto(bob, history: page, marker: marker, author: config.alice.id, jpeg: jpeg)
        print("Both phones returned to the verified relationship, recipient reopened the original note and photo")
    }

    private static func confirmRepair(_ phone: Phone) async throws {
        guard case .repair(let offer) = try await phone.update(),
              case .repair(let waiting) = try await phone.update(), waiting == offer else {
            throw Failure(check: "repair needs confirmation")
        }
        try require(try await phone.update(.repair(offer)) == .ready, "confirmed repair")
    }
}
