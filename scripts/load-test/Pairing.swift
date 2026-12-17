import Foundation

/// Both phones of one couple, which share this process so each can react to the other's writes.
final class Pair {
    let couple: Int
    let devices: [Device]
    let photos: [String]
    /// Live frames by "session:sequence", sent time in milliseconds, for the relay latency.
    var frames: [String: Int64] = [:]
    /// Partner reactions in the run, by the device that should react.
    var inbox: [[Event]] = [[], []]
    /// Whether each person is drawing, which their presence heartbeat reports.
    var drawing = [false, false]
    var relaySent = 0
    var relayReceived = 0

    enum Event {
        case message(UUID)
        case story(UUID, author: UUID)
        case move
    }

    let relay: RelayHelper

    init(couple: Int, devices: [Device], photos: [String], relay: RelayHelper) {
        self.couple = couple
        self.devices = devices
        self.photos = photos
        self.relay = relay
    }

    func partner(of device: Device) -> Device { devices[1 - device.slot] }

    // MARK: Pairing

    /// Both accounts set up their own keys, then pair through a private invitation link, as two new
    /// phones do. Mirrors scripts/encryption-proof/PrivateInviteProof.swift without the lost replies.
    func pair() async throws {
        for device in devices {
            try await device.send("identity:launch")
            if try await device.resolve().state.phase == .setup { try await device.resolve(.create) }
            guard try await device.resolve().state.phase == .ready, try device.identity.coupleID == nil else {
                throw Couple.Stop(stage: "personal vault")
            }
            _ = try await device.measure("identity:seed_name") {
                try await device.client.seedProfileNameIfAbsent(device.name)
            }
            try await device.send("identity:complete_profile_onboarding", ["p_time_zone_id": "Europe/Oslo"])
        }
        let (inviter, joiner) = (devices[0], devices[1])
        let expires = Date(timeIntervalSinceNow: 3_600)
        let invite = try await inviter.measure("pairing:create_pairing_invite") {
            try await LivePairingGateway(client: inviter.client).createInvite(
                operation: .init(clientID: UUID(), clientSequence: 1), expiresAt: expires
            )
        }
        let link = try EncryptionInvitationStore(inviter.storage).share(
            id: invite.id, code: invite.code, expiresAt: expires,
            accountHash: inviter.client.encryption.invitationOwner(inviter.userID, online: false)
        )
        // Only the serialized URL crosses to the other phone, which saves it in its inbox first.
        guard let received = URL(dataRepresentation: Data(try link.url.absoluteString.utf8), relativeTo: nil) else {
            throw Couple.Stop(stage: "link")
        }
        let inbox = EncryptionInvitationStore(LocalStorage(base: joiner.home, install: "inbox"))
        let reference = try inbox.capture(PrivatePairingInvitation(url: received))
        let credential = try inbox.incoming(reference)
        let gateway = LivePairingGateway(client: joiner.client)
        guard let preview = try await joiner.measure("pairing:preview_pairing_invite", {
            try await gateway.previewInvite(inviteCode: credential.code)
        }), preview.inviterUserID == inviter.userID else { throw Couple.Stop(stage: "preview") }
        try EncryptionInvitationStore(joiner.storage).stage(
            credential,
            preview: .init(id: preview.inviteID, code: credential.code, expiresAt: preview.expiresAt,
                           inviterID: preview.inviterUserID),
            accountHash: joiner.client.encryption.invitationOwner(joiner.userID, online: true)
        )
        try inbox.discard(reference)
        guard try await joiner.measure("pairing:accept_pairing_invite", {
            try await gateway.acceptInvite(
                inviteCode: credential.code, operation: .init(clientID: UUID(), clientSequence: 1),
                startedOn: nil, restore: false, privateInviteID: credential.id
            )
        }) != nil else { throw Couple.Stop(stage: "accept") }
        // The invitation check runs on its own as each phone refreshes: proposal, acceptance, ready.
        for _ in 0..<8 {
            var ready = true
            for device in devices {
                if try await device.resolve().state.phase != .ready { ready = false }
            }
            if ready { break }
            try await Task.sleep(for: .seconds(1))
        }
        let one = try inviter.identity, two = try joiner.identity
        guard one.coupleID != nil, one.coupleID == two.coupleID, one.epochID != nil, one.epochID == two.epochID,
              one.partnerID == two.userID, two.partnerID == one.userID else { throw Couple.Stop(stage: "agreement") }
        for device in devices {
            try await device.measure("identity:share_profile_name") { try await device.client.shareProfileNameIfNeeded() }
        }
        Log.event(["k": "paired", "c": couple, "couple_id": one.coupleID?.encryptionID ?? ""])
    }

    /// Every later stage starts like a relaunch: the stored keys must open without a new check.
    func open() async throws {
        for device in devices {
            let state = try await device.resolve().state
            guard state.phase == .ready, try device.identity.epochID != nil else { throw Couple.Stop(stage: "relaunch") }
        }
    }

    // MARK: Shared helpers

    nonisolated struct ThreadRow: Decodable {
        let id: UUID
        let kind: String
        let available: Bool
        enum CodingKeys: String, CodingKey { case id = "thread_id", kind, available }
    }

    /// The couple's chat, made with its first message when there is none yet.
    func coupleThread(_ device: Device) async throws -> UUID {
        let threads: [ThreadRow] = try await device.query("threads:get_conversation_threads")
        if let found = threads.first(where: { $0.kind == "couple" && $0.available }) { return found.id }
        let couple = try device.identity.coupleID!
        let (op, _) = device.op()
        try await device.send("threads:create_couple_thread_with_message", JSON.object(op).merging([
            "p_couple_id": .id(couple), "p_body": .string(Text.message()), "p_media_asset_ids": [],
        ]))
        let again: [ThreadRow] = try await device.query("threads:get_conversation_threads")
        guard let made = again.first(where: { $0.kind == "couple" && $0.available }) else {
            throw Couple.Stop(stage: "couple thread")
        }
        return made.id
    }

    @discardableResult
    func sendMessage(_ device: Device, thread: UUID, reply: UUID? = nil) async throws -> UUID {
        let (op, id) = device.op()
        var args = op.merging(["p_thread_id": .id(thread), "p_body": .string(Text.message()), "p_media_asset_ids": []]) { $1 }
        if let reply { args["p_reply_to_message_id"] = .id(reply) }
        Log.event(["k": "msg", "c": couple, "d": device.slot, "id": id.encryptionID])
        try await device.send("threads:send_thread_message", .object(args))
        return id
    }

    func enableSharing(_ device: Device) async throws {
        let couple = try device.identity.coupleID!
        // Like the app, name the current choice so a change from another device is not overwritten.
        func expected(_ row: Loose) -> JSON { (row["choice_at"] as? String).map(JSON.string) ?? .null }
        let location: Loose = try await device.query("location:get_own_location_sharing")
        let (op, _) = device.op()
        try await device.send("location:update_location_sharing_preference", JSON.object(op).merging([
            "p_couple_id": .id(couple), "p_is_enabled": true, "p_expected_choice_at": expected(location),
            "p_consent_version": "location-sharing-v4", "p_source": "settings_toggle", "p_paused_until": nil,
        ]).merging(try device.expected()))
        let battery: Loose = try await device.query("memberStatus:get_battery_choice")
        try await device.send("memberStatus:set_shares_battery", JSON.object([
            "p_shares": true, "p_choice_at": .date(.now), "p_expected_choice_at": expected(battery),
        ]).merging(try device.expected()))
    }

    func reportLocation(_ device: Device) async throws {
        let couple = try device.identity.coupleID!
        let (op, _) = device.op()
        // Somewhere in Oslo, a few hundred metres apart per couple.
        let latitude = 59.91 + Double(self.couple % 50) * 0.002 + Double.random(in: -0.0005...0.0005)
        let longitude = 10.75 + Double(device.slot) * 0.01 + Double.random(in: -0.0005...0.0005)
        try await device.send("location:update_latest_partner_location", JSON.object(op).merging([
            "p_couple_id": .id(couple), "p_latitude": .number(latitude), "p_longitude": .number(longitude),
            "p_accuracy_m": .number(Double.random(in: 5...35).rounded()), "p_captured_at": .date(.now),
            "p_source": "foreground_open",
        ]).merging(try device.expected()))
    }

    func reportBattery(_ device: Device) async throws {
        try await device.send("memberStatus:report_battery", JSON.object([
            "p_level": .integer(Int64.random(in: 20...100)), "p_charging": .bool(Bool.random()),
            "p_device": "phone", "p_reported_at": .date(.now),
        ]).merging(try device.expected()))
    }

    /// A photo story: reserve, encrypted upload to storage, finalize, post. Returns the story id.
    func postPhoto(_ device: Device) async throws -> UUID {
        let path = photos.randomElement()!
        let data = try Data(contentsOf: URL(filePath: path))
        guard let size = JPEG.size(data) else { throw Couple.Stop(stage: "photo") }
        let couple = try device.identity.coupleID!
        let story = UUID()
        let caption = Text.caption()
        let media = MemoryUploadMedia(
            data: data, purpose: .story, mimeType: "image/jpeg", fileExtension: "jpg",
            width: size.width, height: size.height, accessibilityText: caption, mediaAssetID: UUID()
        )
        let uploaded = try await device.measure("media:upload_photo") {
            try await LiveMemoryMediaUploadService(client: device.client, isSignedIn: { true }).uploadMedia(
                media, memoryMediaID: story, coupleID: couple, reserveOperation: device.operation(),
                finalizeOperation: device.operation()
            )
        }
        _ = try await device.measure("stories:post_story") {
            try await LiveStoriesGateway(client: device.client).post(
                id: story, mediaAssetID: uploaded.mediaAssetID, caption: caption, operation: device.operation()
            )
        }
        return story
    }

    /// The partner opens a story photo: signed link, download, decrypt and check.
    func openPhoto(_ device: Device, story: UUID, author: UUID) async throws {
        let page: Stories = try await device.query("stories:get_stories")
        guard let found = page.stories.first(where: { $0.id == story }) else { throw Couple.Stop(stage: "story") }
        guard let download = try await device.measure("media:get_media_signed_url", {
            try await device.client.authorizedMedia(
                for: found.mediaAssetID, use: .attachment(.init(.story, parentID: story, authorID: author))
            )
        }) else { throw Couple.Stop(stage: "signed url") }
        let bytes = try await device.measure("media:download") {
            let (bytes, response) = try await URLSession.paeonia.data(from: download.url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return bytes
        }
        _ = try download.open(bytes)
        if Bool.random() {
            let (op, _) = device.op()
            try await device.send("reactions:set_reaction", [
                "p_kind": "story", "p_target_id": .id(story), "p_emoji": "❤️", "p_operation": .object(op),
            ])
        }
    }

    func setNote(_ device: Device) async throws {
        _ = try await device.measure("stories:set_note") {
            try await LiveStoriesGateway(client: device.client).setNote(Text.note(), operation: device.operation())
        }
    }
}

/// Synthetic text. Nothing here resembles a real person's content.
nonisolated enum Text {
    private static let words = [
        "tea", "walk", "later", "train", "dinner", "sunny", "cold", "film", "soon", "home", "work", "lunch",
        "running", "late", "tomorrow", "weekend", "plans", "garden", "coffee", "music", "book", "rain",
    ]

    static func message() -> String {
        (0..<Int.random(in: 2...14)).map { _ in words.randomElement()! }.joined(separator: " ")
    }

    // Notes and captions have the app's 60 and 100 character limits.
    static func caption() -> String { String(("load test " + message()).prefix(100)) }
    static func note() -> String { String(("note " + message()).prefix(60)) }
}
