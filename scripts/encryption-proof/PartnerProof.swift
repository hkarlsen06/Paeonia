import Foundation

extension Proof {
    nonisolated private struct Letter: Encodable {
        let p_letter_id: UUID
        let p_expected_owner_id: UUID
        let p_expected_couple_id: UUID
        let p_template_key = "miss_you"
        let p_body: String
        let p_delivery_kind = "now"
        let p_client_operation_id = UUID()
        let p_client_id = UUID()
        let p_client_sequence = 1
        let p_local_created_at = Date()

        var binding: ContentBinding {
            ContentBinding("letter_body", object: p_letter_id.encryptionID,
                           revision: p_client_operation_id.encryptionID, audience: .gated)
        }
    }

    nonisolated private struct ReadLetter: Decodable {
        let body: String?
    }

    static func recoverFromPartner(_ config: Run, _ alice: Phone, _ bob: Phone) async throws {
        try await pair(alice, bob)
        let sender = try alice.client.encryption.requireIdentity()
        guard let couple = sender.coupleID else { throw Failure(check: "partner test requires a couple") }
        let lost = try bob.client.encryption.requireIdentity()
        let marker = "released-" + UUID().encryptionID
        let eligible = Letter(p_letter_id: UUID(), p_expected_owner_id: sender.userID, p_expected_couple_id: couple, p_body: marker)
        let pending = Letter(p_letter_id: UUID(), p_expected_owner_id: sender.userID, p_expected_couple_id: couple,
                             p_body: "unopened-" + UUID().encryptionID)
        for letter in [eligible, pending] {
            let _: ReadLetter = try await alice.client.mutation("letters:send_letter", args: letter)
        }
        // Alice's phone lists what it hands over, so Bob's own letters stay out until she opens them.
        let reply = Letter(p_letter_id: UUID(), p_expected_owner_id: lost.userID, p_expected_couple_id: couple,
                           p_body: "reply-" + UUID().encryptionID)
        let laterReply = Letter(p_letter_id: UUID(), p_expected_owner_id: lost.userID, p_expected_couple_id: couple,
                                p_body: "unopened-reply-" + UUID().encryptionID)
        for letter in [reply, laterReply] {
            let _: ReadLetter = try await bob.client.mutation("letters:send_letter", args: letter)
        }
        let args = ["p_letter_id": eligible.p_letter_id.encryptionID]
        let before: ReadLetter = try await bob.client.mutation("letters:open_letter", args: args)
        try require(before.body == marker, "originally opened item")
        // The same header as the sent letter, so the same key opens it.
        let sealedReply = try bob.client.encryption.sealText(reply.p_body, for: reply.binding)
        let sealedLater = try bob.client.encryption.sealText(laterReply.p_body, for: laterReply.binding)
        let own = ContentBinding("draft", object: lost.userID.encryptionID, revision: UUID().encryptionID, audience: .personal)
        let localDraft = try bob.client.encryption.sealText("privately held", for: own)
        let store = UUID()
        var fresh = try Phone(config.bob, config, "second", store: store)
        try require(try await fresh.update() == .recovery(partnerAvailable: true), "empty recovery store")
        guard case .request(let code, _, .released) = try await fresh.update(.request(.released)),
              let request = try await alice.coordinator.resolve().state.requests.first(where: { $0.scope == .released })
        else { throw Failure(check: "partner request") }
        try await alice.update(.approve(request: request.id, code: code))
        await fresh.replies.dropNextRequest()
        do {
            try await fresh.update()
            throw Failure(check: "expected interruption before replacing the archive")
        } catch is ProofReplies.LostRequest {}
        fresh = try Phone(config.bob, config, "second", store: store)
        try await fresh.loseCompletion()
        fresh = try Phone(config.bob, config, "second", store: store)
        guard case .verify = try await fresh.update() else { throw Failure(check: "fresh identity needs verification") }
        print("Independent approval survived two relaunches, before commit and after a lost reply")
        try Data(store.encryptionID.utf8).write(
            to: config.home.appending(path: config.bob.id.encryptionID).appending(path: "current"), options: .atomic
        )
        try await pair(alice, fresh)
        let current = try fresh.client.encryption.requireIdentity()
        try require(current.deviceID != lost.deviceID && current.epochID != lost.epochID, "fresh epoch")
        let opened: ReadLetter = try await fresh.client.mutation("letters:open_letter", args: args)
        try require(opened.body == marker, "approved history")
        for (value, binding) in [(localDraft, own), (sealedReply, reply.binding), (sealedLater, laterReply.binding)] {
            do {
                _ = try fresh.client.encryption.open(value, for: binding)
                throw Failure(check: "unreleased or private material was transferred")
            } catch is ContentProtectionError {}
        }
        let future = ContentBinding("thread_body", object: UUID().encryptionID, revision: UUID().encryptionID)
        let next = try alice.client.encryption.sealText("fresh", for: future)
        try require(try fresh.client.encryption.openText(next, for: future) == "fresh", "new device access")
        do {
            _ = try bob.client.encryption.open(next, for: future)
            throw Failure(check: "old device access")
        } catch is ContentProtectionError {}
        // The approval holds the key of a letter Alice wrote before it. Only the new installation may open it.
        let unopened = ["p_letter_id": pending.p_letter_id.encryptionID]
        do {
            let _: ReadLetter = try await bob.client.mutation("letters:open_letter", args: unopened)
            throw Failure(check: "old installation opened another letter")
        } catch PaeoniaConvexError.server(code: "42501", message: _) {}
        let waited: ReadLetter = try await fresh.client.mutation("letters:open_letter", args: unopened)
        try require(waited.body == pending.p_body, "letter written before the approval")
        // A current account must make a separate request for a later release.
        let answered: ReadLetter = try await alice.client.mutation(
            "letters:open_letter", args: ["p_letter_id": reply.p_letter_id.encryptionID]
        )
        try require(answered.body == reply.p_body, "reply opened by the partner")
        guard case .request(let readCode, _, .history) = try await fresh.update(.request(.history)),
              let followup = try await alice.coordinator.resolve().state.requests.first(where: { $0.scope == .history })
        else { throw Failure(check: "history request from a verified installation") }
        try await alice.update(.approve(request: followup.id, code: readCode))
        try await fresh.loseCompletion()
        try require(try await fresh.update() == .ready, "independent earlier history approval")
        try require(try fresh.client.encryption.requireIdentity() == current, "history changed current keys")
        try require(try fresh.client.encryption.openText(sealedReply, for: reply.binding) == reply.p_body,
                    "released since first approval")
        for (value, binding) in [(localDraft, own), (sealedLater, laterReply.binding)] {
            do {
                _ = try fresh.client.encryption.open(value, for: binding)
                throw Failure(check: "history gave access beyond what has been shared")
            } catch is ContentProtectionError {}
        }
        try await fresh.saveCurrentKey()
        let restored = try Phone(config.bob, config, "after-approved-reset")
        try require(try await restored.update() == .ready, "approved pins on delayed cloud enable")
        let later: ReadLetter = try await restored.client.mutation("letters:open_letter", args: args)
        try require(later.body == marker, "durable approved history")
        let extra: ReadLetter = try await restored.client.mutation("letters:open_letter", args: unopened)
        try require(extra.body == pending.p_body, "durable unopened letter")
        try require(try restored.client.encryption.openText(sealedReply, for: reply.binding) == reply.p_body,
                    "durable later approval")
        print("Independent further approval added only a letter the partner had since opened, without replacing either identity")
        print("Independent partner approval restored an opened letter and one still unopened, withheld the person's own unopened letters and a private draft, revoked the prior installation, then restored from the new simulated Keychain")
    }
}
