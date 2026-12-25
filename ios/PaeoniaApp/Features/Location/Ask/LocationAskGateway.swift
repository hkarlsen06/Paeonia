import SwiftUI

/// Whether this person can ask for the partner's location, as the server says
/// (`get_location_ask` in `backend/convex/locationAsk.ts`).
nonisolated struct LocationAskReading: Decodable, Equatable, Sendable {
    /// This person shares, the partner has sharing off, and the partner's app shows the ask.
    let canAsk: Bool
    /// This person's own ask waits for the partner.
    var isOpen: Bool
    /// The earliest this person can ask again. Nil before the first ask.
    let nextAskAt: Date?

    enum CodingKeys: String, CodingKey {
        case canAsk = "can_ask"
        case isOpen = "is_open"
        case nextAskAt = "next_ask_at"
    }
}

/// The server calls behind "Ask for location". Saying yes is no call here: the partner turns
/// sharing on, and the server closes the ask.
nonisolated protocol LocationAskGateway: Sendable {
    func readings() -> AsyncStream<LocationAskReading>
    /// Sending the same id again changes nothing.
    func ask(messageID: UUID) async throws
    /// "Not now" to the partner's ask. The partner is not told.
    func decline(messageID: UUID) async throws
}

nonisolated struct LiveLocationAskGateway: LocationAskGateway {
    func readings() -> AsyncStream<LocationAskReading> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
                for await result in live.subscribe("locationAsk:get_location_ask", as: LocationAskReading.self) {
                    if case let .value(reading) = result { continuation.yield(reading) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func ask(messageID: UUID) async throws {
        try await PaeoniaConvexClientProvider.shared.client()
            .mutation("locationAsk:ask_for_location", args: Request(messageID: messageID.uuidString.lowercased()))
    }

    func decline(messageID: UUID) async throws {
        try await PaeoniaConvexClientProvider.shared.client()
            .mutation("locationAsk:decline_location_ask", args: Request(messageID: messageID.uuidString.lowercased()))
    }

    private struct Request: Encodable {
        let messageID: String

        enum CodingKeys: String, CodingKey {
            case messageID = "p_message_id"
        }
    }
}

extension EnvironmentValues {
    /// Where the Us tab and Just us ask for a location and answer. Developer scenarios put in a fixed one.
    @Entry var locationAskGateway: any LocationAskGateway = LiveLocationAskGateway()
}
