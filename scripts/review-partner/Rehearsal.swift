#if os(macOS)
import Foundation

extension Partner {
    /// The other end of the rehearsal lives only on the local, disposable deployment.
    func exercise(_ stage: String) async throws -> Int32 {
        switch stage {
        case "test-register":
            try await prepare()
        case "test-join", "test-return":
            try await join(returning: stage == "test-return")
        case "test-send", "test-read", "test-hint":
            try await chat(stage)
        case "test-expired":
            guard try await resolve().checkedPair?.method == .invitation else { throw Refusal.pair }
            do {
                _ = try await ReviewChat.latest(client)
                throw Refusal.grant
            } catch PaeoniaConvexError.server(code: "42501", message: _) {}
        default: throw Refusal.configuration
        }
        return 0
    }

    private func join(returning: Bool) async throws {
        if returning {
            // Only the disposable buyer has enrolled on a different phone. It has no shared history.
            guard launch.access.relationship == nil, launch.profile.completed != nil,
                  !launch.access.grant.entitled, try await resolve(.startOver).phase == .ready
            else { throw Refusal.account }
        } else {
            try await prepare()
        }
        let text = try String(contentsOf: root.appending(path: "inbox"), encoding: .utf8)
        guard let url = URL(string: text) else { throw Refusal.invitation }
        let link = try PrivatePairingInvitation(url: url)
        let pairing = LivePairingGateway(client: client)
        guard let preview = try await pairing.previewInvite(inviteCode: link.code),
              preview.inviteID == link.id, !preview.hasSafetyWarning, !preview.canRestore else {
            throw Refusal.invitation
        }
        try EncryptionInvitationStore(vault.storage).stage(
            link, preview: .init(
                id: link.id, code: link.code, expiresAt: preview.expiresAt, inviterID: preview.inviterUserID
            ), accountHash: client.encryption.invitationOwner(vault.user, online: true)
        )
        guard try await pairing.acceptInvite(
            inviteCode: link.code, operation: .init(clientID: UUID(), clientSequence: 1),
            startedOn: nil, restore: false, privateInviteID: link.id
        ) != nil, try await resolve().automaticCheck == .invitation,
              try client.encryption.requireIdentity().epochID == nil else { throw Refusal.pair }
    }

    private func chat(_ stage: String) async throws {
        guard try await resolve().checkedPair?.method == .invitation,
              let message = try await ReviewChat.latest(client),
              let text = message.text, message.sender == (try client.encryption.requireIdentity()).partnerID
        else { throw Refusal.content }
        if stage == "test-hint" {
            guard text.contains("column 4") else { throw Refusal.content }
        } else if stage == "test-read" {
            guard text.contains("Your turn!") else { throw Refusal.content }
            try await client.mutation("threads:send_thread_message", args: ReviewChat.Message(
                operation: .init(clientID: UUID(), clientSequence: 1),
                body: "Yes please", thread: message.id
            ))
        } else {
            guard text.contains("Alex") else { throw Refusal.content }
            try await ReviewMedia.verify(client: client, assets: assets)
            try await client.mutation("threads:send_thread_message", args: ReviewChat.Message(
                operation: .init(clientID: UUID(), clientSequence: 1),
                body: "Can we play a game?", thread: message.id
            ))
        }
    }
}
#endif
