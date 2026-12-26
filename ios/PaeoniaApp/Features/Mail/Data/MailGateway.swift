import Foundation

/// The letter backend functions (`backend/convex/letters.ts`). Sending needs a connection,
/// because the photo goes up first, like a story's.
nonisolated protocol MailGateway: Sendable {
    /// Uploads the photo, if any, and sends the letter. Returns it as stored, or nil when it
    /// was deleted before a retry of the same send arrived.
    func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter?
    /// Uploads a new photo, if any, and changes the sealed letter `letter.id` to what `letter`
    /// says. Returns it as stored, or nil when it was deleted after this change landed.
    func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter?
    /// Opens a letter this person received. Returns it with its note and photo.
    func open(id: UUID) async throws -> Letter
    /// Deletes one of this person's letters for both partners. With `unsending` it is refused once
    /// the letter arrived.
    func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws
    /// The page of `list` after `before`.
    func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage
    /// What the composer's delivery step offers at `now`.
    func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions
}

nonisolated struct LiveMailGateway: MailGateway {
    let client: PaeoniaConvexClient
    let uploader: any MemoryMediaUploading

    static func live() throws -> LiveMailGateway {
        let client = try PaeoniaConvexClientProvider.shared.client()
        return LiveMailGateway(client: client, uploader: LiveMemoryMediaUploadService(client: client))
    }

    func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        try await write("letters:send_letter", letter, photo: photo, coupleID: coupleID)
    }

    func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        try await write("letters:edit_letter", letter, photo: photo, coupleID: coupleID)
    }

    /// Uploads `photo` for the letter, or keeps the photo it has on the server, then calls `name`.
    private func write(
        _ name: String, _ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID
    ) async throws -> Letter? {
        let identity = try client.encryption.requireIdentity()
        guard identity.coupleID == coupleID, identity.epochID != nil else { throw ContentProtectionError.unverified }
        var mediaAssetID = letter.content.storedPhotoID
        if let photo {
            mediaAssetID = try await uploader.uploadMedia(
                photo,
                memoryMediaID: letter.id,
                coupleID: coupleID,
                reserveOperation: letter.operations.reserve,
                finalizeOperation: letter.operations.finalize
            ).mediaAssetID
        }
        return try await client.mutation(name, args: SendLetterRequest(
            letter: letter, mediaAssetID: mediaAssetID, ownerID: identity.userID, coupleID: coupleID
        ))
    }

    func open(id: UUID) async throws -> Letter {
        try await client.mutation("letters:open_letter", args: OpenLetterRequest(id: id))
    }

    func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {
        try await client.mutation(
            "letters:delete_letter",
            args: DeleteLetterRequest(id: id, unsending: unsending, operation: ClientOperationFields(operation))
        )
    }

    func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage {
        let page: MailPage = try await client.query(
            "letters:get_older_letters",
            args: OlderLettersRequest(list: list, before: before, limit: limit)
        )
        // The reader that opens the page cannot see which list was asked for. A letter
        // belongs under Sent only when this person signed it.
        let author = try client.encryption.requireIdentity().userID
        guard page.letters.allSatisfy({ ($0.authorUserID == author) == (list == .sent) }) else {
            throw ContentProtectionError.wrongContext
        }
        return page
    }

    func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions {
        var options: MailDeliveryOptions = try await client.query(
            "letters:get_letter_delivery_options",
            args: DeliveryOptionsRequest(now: now)
        )
        // The server knows the visit calendar. Only this phone can compare the two fixes.
        if options.bothShareLocation && !options.togetherNow {
            let identity = try client.encryption.requireIdentity()
            guard await LiveLocationGateway.permitsMeeting(for: identity) else {
                options.bothShareLocation = false
                return options
            }
            let local: [String: Bool]? = try await client.query("location:get_meeting_positions")
            guard try identity == client.encryption.requireIdentity() else { throw ContentProtectionError.wrongContext }
            options.togetherNow = local?["together_now"] == true
        }
        return options
    }
}

/// `p_open_when` on a letter request says that this app knows "Open when" letters. The server
/// shows and opens none of them without it.
nonisolated private struct OpenLetterRequest: Encodable {
    let id: UUID
    let takesOpenWhen = true

    enum CodingKeys: String, CodingKey {
        case id = "p_letter_id"
        case takesOpenWhen = "p_open_when"
    }
}

nonisolated private struct OlderLettersRequest: Encodable {
    let list: MailboxTab
    let before: LetterCursor
    let limit: Int

    enum CodingKeys: String, CodingKey {
        case list = "p_list"
        case beforeAt = "p_before_at"
        case beforeID = "p_before_id"
        case limit = "p_limit"
        case takesOpenWhen = "p_open_when"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(list, forKey: .list)
        try container.encode(before.at, forKey: .beforeAt)
        try container.encode(before.id, forKey: .beforeID)
        try container.encode(limit, forKey: .limit)
        try container.encode(true, forKey: .takesOpenWhen)
    }
}

nonisolated private struct DeliveryOptionsRequest: Encodable {
    let now: Date

    enum CodingKeys: String, CodingKey {
        case now = "p_now"
    }
}

nonisolated private struct SendLetterRequest: Encodable {
    let letter: LetterSend
    let mediaAssetID: UUID?
    let ownerID: UUID
    let coupleID: UUID

    enum CodingKeys: String, CodingKey {
        case id = "p_letter_id"
        case templateKey = "p_template_key"
        case body = "p_body"
        case mediaAssetID = "p_media_asset_id"
        case deliveryKind = "p_delivery_kind"
        case deliverAt = "p_deliver_at"
        case occasion = "p_occasion"
        case goodbye = "p_goodbye"
        case takesOpenWhen = "p_open_when"
        case expectedOwnerID = "p_expected_owner_id"
        case expectedCoupleID = "p_expected_couple_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(letter.id, forKey: .id)
        try container.encode(ownerID, forKey: .expectedOwnerID)
        try container.encode(coupleID, forKey: .expectedCoupleID)
        try container.encode(letter.content.templateKey, forKey: .templateKey)
        try container.encode(letter.content.trimmedBody, forKey: .body)
        try container.encodeIfPresent(mediaAssetID, forKey: .mediaAssetID)
        try container.encode(letter.content.delivery.kind, forKey: .deliveryKind)
        if case let .at(date) = letter.content.delivery {
            try container.encode(date, forKey: .deliverAt)
        }
        try container.encodeIfPresent(letter.content.delivery.occasion?.settled, forKey: .occasion)
        try container.encodeIfPresent(letter.goodbye, forKey: .goodbye)
        try container.encode(true, forKey: .takesOpenWhen)
        try ClientOperationFields(letter.operations.send).encode(to: encoder)
    }
}

nonisolated private struct DeleteLetterRequest: Encodable {
    let id: UUID
    let unsending: Bool
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case id = "p_letter_id"
        case unsending = "p_unsend"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(unsending, forKey: .unsending)
        try operation.encode(to: encoder)
    }
}
