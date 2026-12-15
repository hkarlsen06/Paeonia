import Foundation

extension ImportProof {
    static func renewDevices(_ alice: TestPhone, _ bob: TestPhone, _ setup: Setup, _ home: URL) async throws {
        guard let old = try await alice.coordinator.resolve().session, let epoch = old.identity.epochID else {
            throw Failure("missing verified session")
        }
        var phones = [alice]
        for index in 2...32 {
            let directory = home.appending(path: "phone-\(index)")
            let phone = try TestPhone("owner", user: setup.owner, home: directory, syncing: alice)
            try await verify(phone.update() == .ready, "cloud enrollment")
            phones.append(phone)
        }
        let fresh = try TestPhone("owner", user: setup.owner, home: home.appending(path: "fresh"), syncing: alice) {
            _ = try ImportTransport.exchange(["event": "signOut"])
        }
        for _ in 1...2 {
            let offer = try await fresh.coordinator.resolve()
            try verify(offer.state.phase == .renewDevices(archive: old.archiveID), "renewal offer")
            try verify(offer.session == nil, "unconfirmed access")
        }
        do {
            _ = try await fresh.update(.renewDevices(archive: UUID()))
            throw Failure("stale confirmation accepted")
        } catch ContentProtectionError.staleRevision {}
        try await rejectMissingWitness(fresh, couple: setup.couple)

        let result = try await fresh.coordinator.resolve(.renewDevices(archive: old.archiveID))
        guard let personal = result.session, case .verify = result.state.phase,
              personal.identity.epochID == nil, !result.state.cloudRecoveryEnabled,
              personal.archiveKey != old.archiveKey, personal.archives[old.archiveID] == old.archiveKey,
              try await bob.coordinator.resolve().state.change == .partner else {
            throw Failure("personal recovery before rechecking codes")
        }
        try await confirmPair(fresh, bob, couple: setup.couple)
        guard let restored = try await fresh.coordinator.resolve().session,
              let partner = try await bob.coordinator.resolve().session,
              restored.identity.epochID != epoch, restored.epochs == partner.epochs,
              restored.epochs[epoch] == old.epochs[epoch] else { throw Failure("lost epoch") }
        try await checkPersonalNames(fresh, bob)
        try await checkDraft(fresh, bob, setup)
        try await checkChat(fresh, setup)
        try await checkShared(bob, setup)
        try await checkRetiredPhones(phones, fresh, bob, setup)
    }

    // Sign the entire receipt without a witness. Stripping one in transit would only test the outer signature.
    private static func rejectMissingWitness(_ fresh: TestPhone, couple: UUID) async throws {
        let gateway = EncryptionGateway(client: fresh.client)
        guard let owner = try await gateway.directory().account.current(),
              let endpoint = try await fresh.coordinator.localEndpoint(owner) else { throw Failure("recovered owner") }
        let next = try endpoint.archive.rotated(retaining: couple)
        let (change, _) = try await fresh.coordinator.replacement(
            owner, archive: next, keys: InstallationKeys(), reason: .rotate(endpoint.keys)
        )
        do {
            try await gateway.restoreArchives(VaultRestoration(records: [VaultReceipt(change)], archive: next))
            throw Failure("unlisted signer accepted without its certificate")
        } catch PaeoniaConvexError.server(code: "42501", message: _) {}
    }

    private static func checkRetiredPhones(
        _ phones: [TestPhone], _ fresh: TestPhone, _ bob: TestPhone, _ setup: Setup
    ) async throws {
        for phone in phones {
            do {
                _ = try await LiveStoriesGateway(client: phone.client).submitNote(
                    "old-" + setup.marker, owner: setup.owner, couple: setup.couple,
                    operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
                )
                throw Failure("retired shared write")
            } catch PaeoniaConvexError.server(code: "42501", message: _) {}
            do {
                try await phone.client.mutation("partnerNickname:set_partner_nickname", args: ["p_nickname": "Former"])
                throw Failure("retired personal write")
            } catch PaeoniaConvexError.server(code: "42501", message: _) {}
            do {
                let _: Stories = try await phone.client.query("stories:get_stories")
                throw Failure("retired reader")
            } catch PaeoniaConvexError.server(code: "42501", message: _) {}
            try verify(try await phone.coordinator.resolve().session == nil, "retired session")
        }
        let text = "renewed-" + setup.marker
        let saved = try await LiveStoriesGateway(client: fresh.client).submitNote(
            text, owner: setup.owner, couple: setup.couple,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
        )
        let page: Stories = try await bob.client.query("stories:get_stories")
        try verify(saved?.text == text && page.notes.contains { $0.text == text }, "note after renewal")
    }
}
