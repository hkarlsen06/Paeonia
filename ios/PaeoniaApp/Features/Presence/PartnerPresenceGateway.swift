import Foundation

/// The `appPresence:*` functions (`backend/convex/appPresence.ts`), and the couple's presence room on
/// the relay.
nonisolated protocol PartnerPresenceGateway: Sendable {
    /// A heartbeat while the app is in front, saying whether the drawing is open and which memory
    /// photo is on screen, or leaving.
    func setInApp(_ isInApp: Bool, isDrawing: Bool, memoryPhoto: MemoryPhotoPlace?) async throws
    /// "Show when I'm here". Returns the setting the server saved.
    func setShowsPresence(_ shows: Bool) async throws -> Bool
    /// Every reading of the presence query for the couple. Nil while the subscription is down,
    /// when nobody can say the partner is still here.
    func readings(coupleID: UUID) -> AsyncStream<PartnerPresenceReading?>
    /// Connects to the couple's presence room on the relay. Nil where there is no relay.
    @MainActor func openRelay(coupleID: UUID) -> (any PresenceRelayLink)?
}

nonisolated struct LivePartnerPresenceGateway: PartnerPresenceGateway {
    let client: PaeoniaConvexClient

    func setInApp(_ isInApp: Bool, isDrawing: Bool, memoryPhoto: MemoryPhotoPlace?) async throws {
        try await client.mutation(
            "appPresence:set_app_presence",
            args: SetAppPresenceRequest(
                present: isInApp, drawing: isDrawing, memoryPhoto: memoryPhoto.map(MemoryPhotoArgument.init)))
    }

    func setShowsPresence(_ shows: Bool) async throws -> Bool {
        let row: ShowsPresenceRow = try await client.mutation(
            "appPresence:set_shows_presence", args: SetShowsPresenceRequest(shows: shows))
        return row.showsPresence
    }

    func readings(coupleID: UUID) -> AsyncStream<PartnerPresenceReading?> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
                for await result in live.subscribe("appPresence:get_partner_presence", as: PartnerPresenceRow.self) {
                    switch result {
                    case let .value(row): continuation.yield(row.reading(coupleID: coupleID))
                    case .failure: continuation.yield(nil)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor func openRelay(coupleID: UUID) -> (any PresenceRelayLink)? {
        LivePresenceRelayLink(coupleID: coupleID, client: client)
    }
}

/// A build without a backend: nobody is ever here.
nonisolated struct UnavailablePartnerPresenceGateway: PartnerPresenceGateway {
    struct Unavailable: Error {}

    func setInApp(_: Bool, isDrawing _: Bool, memoryPhoto _: MemoryPhotoPlace?) throws {
        throw Unavailable()
    }

    func setShowsPresence(_: Bool) throws -> Bool {
        throw Unavailable()
    }

    func readings(coupleID _: UUID) -> AsyncStream<PartnerPresenceReading?> {
        AsyncStream { $0.yield(nil) }
    }

    @MainActor func openRelay(coupleID _: UUID) -> (any PresenceRelayLink)? { nil }
}

extension LivePartnerPresenceGateway {
    static func make() -> any PartnerPresenceGateway {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return UnavailablePartnerPresenceGateway()
        }
        return LivePartnerPresenceGateway(client: client)
    }
}

// MARK: - Wire format

nonisolated private struct SetAppPresenceRequest: Encodable {
    let present: Bool
    let drawing: Bool
    let memoryPhoto: MemoryPhotoArgument?

    enum CodingKeys: String, CodingKey {
        case present = "p_present"
        case drawing = "p_drawing"
        case memoryPhoto = "p_memory_photo"
    }

    // `p_memory_photo` is required, so no photo is an explicit `null`. The synthesized encoder
    // would leave the key out.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(present, forKey: .present)
        try container.encode(drawing, forKey: .drawing)
        try container.encode(memoryPhoto, forKey: .memoryPhoto)
    }
}

/// A memory photo as the server names it (`MemoryPhotoPlace` in `backend/convex/lib/presence.ts`).
nonisolated struct MemoryPhotoArgument: Codable, Sendable {
    let memoryID: UUID
    let mediaID: UUID

    init(_ place: MemoryPhotoPlace) {
        memoryID = place.memoryID
        mediaID = place.mediaAssetID
    }

    var place: MemoryPhotoPlace {
        MemoryPhotoPlace(memoryID: memoryID, mediaAssetID: mediaID)
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "memory_id"
        case mediaID = "media_id"
    }
}

nonisolated private struct SetShowsPresenceRequest: Encodable {
    let shows: Bool

    enum CodingKeys: String, CodingKey {
        case shows = "p_shows"
    }
}

nonisolated private struct ShowsPresenceRow: Decodable {
    let showsPresence: Bool

    enum CodingKeys: String, CodingKey {
        case showsPresence = "shows_presence"
    }
}

nonisolated struct PartnerPresenceRow: Decodable, Sendable {
    struct Partner: Decodable, Sendable {
        let games: [GameKind]
        let drawing: Bool
        let memoryPhoto: MemoryPhotoArgument?
        let chat: ChatPlace?
        let typing: ChatPlace?

        enum CodingKeys: String, CodingKey {
            case games, drawing, chat, typing
            case memoryPhoto = "memory_photo"
        }
    }

    /// A chat as the server names it (`ChatPlace` in `backend/convex/lib/threadSubjects.ts`), with
    /// the fields a thread row names its subject with.
    struct ChatPlace: Decodable, Sendable {
        let kind: String
        let dailyQuestionID: UUID?
        let memoryID: UUID?
        let storyID: UUID?
        let gameKind: GameKind?

        enum CodingKeys: String, CodingKey {
            case kind
            case dailyQuestionID = "daily_question_id"
            case memoryID = "memory_id"
            case storyID = "story_id"
            case gameKind = "game_kind"
        }

        func subject(coupleID: UUID) -> ThreadChatSubject? {
            ThreadChatSubject(
                kind: kind, coupleID: coupleID, dailyQuestionID: dailyQuestionID, memoryID: memoryID,
                storyID: storyID, gameKind: gameKind)
        }
    }

    let showsPresence: Bool
    let partnerShowsPresence: Bool
    let partner: Partner?

    enum CodingKeys: String, CodingKey {
        case showsPresence = "shows_presence"
        case partnerShowsPresence = "partner_shows_presence"
        case partner
    }

    /// The rooms name only a chat, the drawing and games, so the place is the nearest of them: a chat
    /// over a game is the chat, and of several games, the last in `GameKind` order.
    func reading(coupleID: UUID) -> PartnerPresenceReading {
        PartnerPresenceReading(
            showsPresence: showsPresence,
            partnerShowsPresence: partnerShowsPresence,
            partner: partner.map { partner in
                let chat = partner.chat?.subject(coupleID: coupleID)
                let place: AppPlace? = chat.map(AppPlace.chat)
                    ?? (partner.drawing ? .drawing : nil)
                    ?? partner.games.last.map(AppPlace.game)
                return PartnerPresence(
                    place: place,
                    memoryPhoto: partner.memoryPhoto?.place,
                    typing: partner.typing?.subject(coupleID: coupleID))
            })
    }
}
