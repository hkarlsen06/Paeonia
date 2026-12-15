import Foundation

extension ImportProof {
    nonisolated private struct Joined: Decodable { let couple: UUID }

    nonisolated private struct RawPage: Decodable {
        struct Note: Decodable { let text: String? }
        let notes: [Note]
    }

    static func changePartner(
        _ alice: TestPhone, _ bob: TestPhone, _ carol: TestPhone, _ setup: Setup, _ home: URL
    ) async throws {
        let original = try alice.client.encryption.requireIdentity()
        let waiting = try await pendingApproval(bob, setup, home)
        let gateway = LiveStoriesGateway(client: alice.client)
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let pending = "held-" + setup.marker
        do {
            _ = try await gateway.submitNote(pending, owner: setup.owner, couple: setup.couple, operation: operation)
            throw Failure("missing interrupted send")
        } catch let error as URLError where error.code == .networkConnectionLost {}

        _ = try ImportTransport.exchange(["event": "leave"])
        try await verify(alice.update() == .ready, "personal archive after separation")
        try verify(try alice.client.encryption.requireIdentity().coupleID == nil, "ended relationship")
        try await verify(carol.update() == .setup, "new partner setup")
        try await verify(carol.update(.create) == .ready, "new partner vault")
        let joined = try JSONDecoder().decode(Joined.self, from: ImportTransport.exchange(["event": "join"]))
        try await confirmPair(alice, carol, couple: joined.couple)
        let current = try alice.client.encryption.requireIdentity()
        try verify(current.deviceID == original.deviceID && current.partnerID == setup.next &&
            current.epochID != nil && current.epochID != original.epochID, "new relationship on original device")
        try await verify(waiting.update() == .recovery(partnerAvailable: true), "prior approval withdrawn")
        try verify((try? waiting.client.encryption.requireIdentity()) == nil, "recovery still locked")
        do {
            _ = try await gateway.submitNote(pending, owner: setup.owner, couple: setup.couple, operation: operation)
            throw Failure("old operation retargeted")
        } catch ContentProtectionError.revoked {}

        let fresh = try await checkNotes(alice, bob, carol, setup, couple: joined.couple)
        try await checkExportAfterPairing(alice, setup, current: fresh)
    }

    private static func pendingApproval(_ bob: TestPhone, _ setup: Setup, _ home: URL) async throws -> TestPhone {
        let phone = try TestPhone("owner", user: setup.owner, home: home.appending(path: "replacement"))
        guard case .request(let code, _, .released) = try await phone.update(.request(.released)),
              let request = try await bob.coordinator.resolve().state.requests.first(where: { $0.scope == .released })
        else { throw Failure("request to former partner") }
        try await bob.update(.approve(request: request.id, code: code))
        let issued = try await EncryptionGateway(client: phone.client).fetchRequest(request.id)
        try verify(issued.approval != nil && issued.coupleID == setup.couple, "approved before breakup")
        return phone
    }

    private static func checkNotes(
        _ alice: TestPhone, _ bob: TestPhone, _ carol: TestPhone, _ setup: Setup, couple: UUID
    ) async throws -> String {
        let path = "stories:get_stories"
        let earlier = try bob.raw(path)
        let empty: Stories = try await carol.client.query(path)
        try verify(empty.notes.isEmpty && empty.stories.isEmpty, "no former notes in new feed")
        for reader in [alice, carol] {
            try rejectLateFrame(earlier, on: reader)
            try await checkEmptyChat(reader, priorThread: setup.thread)
        }
        let gateway = LiveStoriesGateway(client: alice.client)
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let fresh = "fresh-" + setup.marker
        let sent = try await gateway.submitNote(fresh, owner: setup.owner, couple: couple, operation: operation)
        let result: Stories = try await carol.client.query(path)
        try verify(sent?.text == fresh && result.notes.map(\.text) == [fresh], "new partner read")

        // Bob remained offline and still has the earlier verified session. Revocation cannot
        // erase a copy Bob already held, but that session must never open the next relationship.
        let saved = try bob.live(Stories.self, path)
        try verify(saved.notes.contains { $0.text == "note-" + setup.marker }, "already delivered note")
        try rejectLateFrame(carol.raw(path), on: bob)
        try await verify(bob.update() == .ready, "former partner keeps personal archive")
        try rejectLateFrame(earlier, on: bob)
        return fresh
    }

    private static func rejectLateFrame(_ frame: Data, on phone: TestPhone) throws {
        do {
            _ = try ContentWire.live(frame, path: "stories:get_stories", encryption: phone.client.encryption)
            throw Failure("late frame from another relationship")
        } catch ContentProtectionError.wrongContext {}

        // Even if the outer page was not checked, its signed field still belongs to the other pair.
        let page = try JSONDecoder().decode(RawPage.self, from: frame)
        guard let wire = page.notes.compactMap(\.text).first else { throw Failure("missing sealed note") }
        let header = try ContentCipher.inspect(wire)
        do {
            _ = try phone.client.encryption.open(wire, for: header.binding, author: header.author)
            throw Failure("note from another relationship")
        } catch ContentProtectionError.wrongContext {}
    }
}
