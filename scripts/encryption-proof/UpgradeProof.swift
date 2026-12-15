import Foundation

/// IDs and bytes belong to the disposable, locally seeded pre-enrollment
/// database. Each stage starts a new process and reconstructs both readers.
nonisolated struct UpgradeProof: Decodable {
    let thread: UUID
    let message: UUID
    let story: UUID
    let media: UUID

    private struct Launch: Decodable {
        struct Profile: Decodable { let display_name: String? }
        struct Access: Decodable {
            struct Pair: Decodable { let partner_account_name: String? }
            let relationship_state: Pair
        }
        let profile: Profile
        let access: Access
    }

    private struct Read: Encodable {
        let p_thread_id: UUID
        let p_limit = 10
    }

    private struct Page: Decodable {
        struct Message: Decodable {
            let message_id: UUID
            let sender_user_id: UUID
            let body: String?
        }
        let messages: [Message]
    }

    @MainActor func run(_ input: Run, _ alice: Phone, _ bob: Phone) async throws {
        PaeoniaConvexClient.setCallObserver { event in
            if case let .failed(_, path, _) = event { print("Upgrade failed " + path) }
        }
        guard let jpeg = input.frame, let marker = input.marker,
              try await alice.update() == .ready, try await bob.update() == .ready else {
            throw Proof.Failure(check: "upgrade devices")
        }
        if input.stage == "upgrade-import" {
            for (index, phone) in [alice, bob].enumerated() {
                print("Upgrade owner \(index + 1)")
                let identity = try phone.client.encryption.requireIdentity()
                let count = try await phone.client.importEarlierData(for: identity) {
                    if $0.processingFiles { print("Upgrade converted \($0.converted)") }
                }
                print("Upgrade unsupported \(count)")
                try Proof.require(count == 0, "upgrade incomplete")
                try await phone.client.shareProfileNameIfNeeded()
            }
            print("Both owners completed import")
            return
        }
        for (phone, name, peer) in [(alice, "Aster", "Juniper"), (bob, "Juniper", "Aster")] {
            let client = phone.client
            let launch: Launch = try await client.mutation("identity:launch")
            try Proof.require(launch.profile.display_name == name, "owned profile")
            try Proof.require(launch.access.relationship_state.partner_account_name == peer, "shared profile")
            let page: Page = try await client.query("threads:get_thread_messages", args: Read(p_thread_id: thread))
            try Proof.require(page.messages.contains {
                $0.message_id == message && $0.sender_user_id == input.alice.id && $0.body == "Catch the later ferry"
            }, "imported message")
            try Proof.require(page.messages.contains {
                $0.sender_user_id == input.bob.id && $0.body == "At the pier"
            }, "imported reply")
            let feed: Stories = try await client.query("stories:get_stories")
            try Proof.require(feed.notes.contains { $0.userID == input.alice.id && $0.text == "Keep the map" }, "first note")
            try Proof.require(feed.notes.contains { $0.userID == input.bob.id && $0.text == "The harbor is quiet" }, "second note")
            guard let item = feed.stories.first(where: { $0.id == story }), item.mediaAssetID == media,
                  item.caption == marker, item.accessibilityText == "Synthetic beach dessert",
                  let reference = try await client.authorizedMedia(
                      for: media, use: .attachment(.init(.story, parentID: story, authorID: input.alice.id))
                  ) else { throw Proof.Failure(check: "imported photo and description") }
            let (bytes, response) = try await URLSession.paeonia.data(from: reference.url)
            try Proof.require((response as? HTTPURLResponse)?.statusCode == 200, "imported photo download")
            try Proof.require(try reference.open(bytes) == jpeg, "imported photo bytes")
        }
        print("Reopened after import on both devices with the exact photo, description, notes, messages and profile names")
    }
}
