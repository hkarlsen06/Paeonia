import Foundation
import Observation

/// Each visit to Check codes listens only while that screen is open. Delayed
/// writes, foreground returns and repeated subscription values should never
/// put someone back on a page they dismissed.
@MainActor
@Observable
final class PartnerCheckGuide {
    typealias Channel = PartnerCheckChannel

    struct Suggestion: Equatable {
        let channel: Channel
        let id: UUID
        let method: PartnerCheckChoice
    }

    private(set) var suggestion: Suggestion?
    private let encryption: PaeoniaEncryption
    private let feed: LiveQueryService
    private let send: (Channel.Command) async throws -> Void
    private var selected: (channel: Channel, id: UUID)?
    private var seen: Set<UUID> = []
    private var lastWrite: Task<Void, Never>?

    init(
        encryption: PaeoniaEncryption = .shared,
        feed: LiveQueryService? = nil,
        send: @escaping (Channel.Command) async throws -> Void = { command in
            let client = try PaeoniaConvexClientProvider.shared.client()
            let path = command.sealed == nil ? "partnerChecks:clear" : "partnerChecks:choose"
            try await client.mutation(path, args: command)
        }
    ) {
        self.encryption = encryption
        self.feed = feed ?? LiveQueryService(
            transport: ConvexLiveTransport(connection: .shared), encryption: encryption
        )
        self.send = send
    }

    func watch(_ channel: Channel) async {
        guard let owner = try? encryption.requireOnlineIdentity() else { return }
        let generation = encryption.accessGeneration
        let changes = feed.subscribe(
            "partnerChecks:state",
            args: ["couple_id": channel.verification.couple.encryptionID, "scope": channel.scope],
            as: Channel.State.self
        )
        for await change in changes {
            guard !Task.isCancelled, encryption.accessGeneration == generation,
                  (try? encryption.requireOnlineIdentity()) == owner else { return }
            if case let .value(state) = change, let choice = state.choice {
                receive(choice, on: channel)
            }
        }
    }

    func receive(_ choice: Channel.Choice, on channel: Channel) {
        guard !seen.contains(choice.id),
              let method = try? encryption.openGuide(channel, choice: choice) else { return }
        seen.insert(choice.id)
        selected = (channel, choice.id)
        suggestion = Suggestion(channel: channel, id: choice.id, method: method)
    }

    func choose(_ method: PartnerCheckChoice, on channel: Channel) {
        guard let request = try? encryption.guideRequest(channel, method: method) else { return }
        dismiss()
        seen.insert(request.id)
        selected = (channel, request.id)
        write(request)
    }

    func dismiss() {
        suggestion = nil
        guard let previous = selected else { return }
        selected = nil
        if let request = try? encryption.dismissGuide(previous.channel, id: previous.id) { write(request) }
    }

    /// Always finish a dismissal before sending another choice. A slow or
    /// unavailable relay must never block a direct, in-person check.
    private func write(_ request: Channel.Command) {
        let generation = encryption.accessGeneration
        lastWrite = Task { [lastWrite, encryption, send] in
            await lastWrite?.value
            guard encryption.accessGeneration == generation else { return }
            try? await send(request)
        }
    }
}
