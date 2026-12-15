import Foundation

extension Proof {
    static func rotateSigner(_ owner: Phone, partner: Phone) async throws {
        let previous = try owner.client.encryption.requireIdentity()
        let rotation = try await owner.resolve(.rotate)
        guard case .awaitingConfirmation(let code) = rotation.state.phase,
              rotation.state.automaticCheck == .continuity,
              let rotated = rotation.session?.identity, rotated.deviceID != previous.deviceID,
              rotated.epochID == nil else { throw Failure(check: "continuing a verified partnership") }
        let peer = try await partner.resolve()
        guard case .verify = peer.state.phase, peer.state.automaticCheck == nil,
              peer.session?.identity.epochID == nil else { throw Failure(check: "partner must confirm the new key") }
        try require(try await partner.update(.verify(code: code)) == .ready, "partner confirmation")
        try await requireAgreement(owner, partner)
        try require(try owner.client.encryption.requireIdentity().epochID != previous.epochID, "new relationship key")
        print("Independent partner confirmed the replacement key with one code")
    }

    /// Record a note with a lost reply and an interrupted story after the
    /// upload but before the post. The app is relaunched after changing keys.
    static func retryAfterRotation(_ config: Run, _ alice: Phone, _ bob: Phone) async throws {
        try await pair(alice, bob)
        let old = try alice.client.encryption.requireIdentity()
        guard let couple = old.coupleID, let epoch = old.epochID, let jpeg = config.frame, let marker = config.marker
        else { throw Failure(check: "rotation input") }
        let base = UUID()
        func operation(_ sequence: Int64) -> SyncClientOperation {
            .init(clientID: base, clientSequence: sequence)
        }
        let note = operation(1)
        let reserve = operation(2)
        let finalize = operation(3)
        let post = operation(4)
        let asset = UUID()
        let story = UUID()
        let media = MemoryUploadMedia(
            data: jpeg, purpose: .story, mimeType: "image/jpeg", fileExtension: "jpg",
            width: 20, height: 10, accessibilityText: marker, mediaAssetID: asset
        )
        let original = try await LiveStoriesGateway(client: alice.client).setNote(marker, operation: note)
        let first = try await LiveMemoryMediaUploadService(client: alice.client, isSignedIn: { true })
            .uploadMedia(media, memoryMediaID: story, coupleID: couple, reserveOperation: reserve, finalizeOperation: finalize)
        try require(first.mediaAssetID == asset, "asset reserved")
        let before = try alice.client.encryption.requireIdentity()
        try await PaeoniaEncryption.$pendingIdentity.withValue(before) {
            let client = alice.client
            try require(try await client.wasCommitted(note, kind: "set_note", previousEpoch: epoch), "same-key receipt")
            try require(try await !client.wasCommitted(post, kind: "post_story", previousEpoch: epoch), "same-key absence")
        }
        try await rotateSigner(alice, partner: bob)
        do {
            try await alice.update(.enableCloudRecovery(device: before.deviceID))
            throw Failure(check: "stale iCloud decision")
        } catch ContentProtectionError.staleRevision {}
        try await alice.saveCurrentKey()
        let reopened = try Phone(config.alice, config, "first")
        try require(try await reopened.update() == .ready, "restart after rotation")
        let client = reopened.client
        let current = try client.encryption.requireIdentity()
        try require(current.deviceID != before.deviceID && epoch != current.epochID, "fresh keys")
        try await PaeoniaEncryption.$pendingIdentity.withValue(current) {
            do {
                _ = try await LiveStoriesGateway(client: client).setNote(marker, operation: note)
                throw Failure(check: "note bypassed confirmation")
            } catch let change as RotationRequired {
                try require(change.previousEpoch == epoch, "original note epoch")
            }
            try require(try await client.wasCommitted(note, kind: "set_note", previousEpoch: epoch), "note committed")
            let uploader = LiveMemoryMediaUploadService(client: client, isSignedIn: { true })
            do {
                _ = try await uploader.uploadMedia(
                    media, memoryMediaID: story, coupleID: couple, reserveOperation: reserve, finalizeOperation: finalize
                )
                throw Failure(check: "media bypassed confirmation")
            } catch let change as RotationRequired {
                try require(change.previousEpoch == epoch, "original asset epoch")
            }
            try require(try await !client.wasCommitted(post, kind: "post_story", previousEpoch: epoch), "post unsent")
            try await PaeoniaEncryption.$retryEpoch.withValue(epoch) {
                let updated = try await uploader.uploadMedia(
                    media, memoryMediaID: story, coupleID: couple, reserveOperation: reserve, finalizeOperation: finalize
                )
                try require(updated.mediaAssetID == asset, "stable media identity")
                _ = try await LiveStoriesGateway(client: client).post(
                    id: story, mediaAssetID: asset, caption: marker, operation: post
                )
            }
            try require(try await client.wasCommitted(post, kind: "post_story", previousEpoch: epoch), "post committed")
        }
        let feed: Stories = try await bob.client.query("stories:get_stories")
        let notes = feed.notes.filter { $0.userID == config.alice.id }
        try require(notes.count == 1 && notes.first?.createdAt == original?.createdAt, "no duplicate note")
        let rows = feed.stories.filter { $0.id == story }
        guard rows.count == 1, let row = rows.first, row.mediaAssetID == asset,
              row.caption == marker, row.accessibilityText == marker,
              let download = try await bob.client.authorizedMedia(
                for: asset, use: .attachment(.init(.story, parentID: story, authorID: old.userID))
              ) else { throw Failure(check: "new story") }
        let (body, _) = try await URLSession.paeonia.data(from: download.url)
        try require(try download.open(body) == jpeg, "rotated JPEG")
        print("Recipient recovered one note and one interrupted story after rotation, restart and receipt reconciliation")
    }
}
