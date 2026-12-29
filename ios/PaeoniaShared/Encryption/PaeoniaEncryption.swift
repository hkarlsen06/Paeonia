import CryptoKit
import Foundation
import Synchronization

/// Signals that a specific old operation needs its receipt checked under
/// the current approved installation before it can make any further writes.
package nonisolated struct RotationRequired: Error, Equatable, Sendable {
    package let previousEpoch: UUID

    package init(previousEpoch: UUID) {
        self.previousEpoch = previousEpoch
    }
}

/// The queued change has no safe automatic retry. Keep the local draft for
/// review. An expired URL or a temporary loss of access remains retryable.
package nonisolated struct DeliveryUnconfirmed: Error {
    package init() {}
}

package nonisolated final class PaeoniaEncryption: Sendable {
    package static let shared = PaeoniaEncryption()
    @TaskLocal package static var pendingIdentity: EncryptionIdentity?
    @TaskLocal package static var retryEpoch: UUID?
    package static var retryAfterRotation: Bool { retryEpoch != nil }

    private struct State {
        var keys: EncryptionSession?
        var offline = false
        /// Kept when the same phone is approved, even if it gets more history.
        var confirmationID: UUID?
        var confirming: Bool { offline && confirmationID != nil }
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
        var generation: UInt64 = 0
        var signingOut = false

        mutating func takeWaiters() -> [CheckedContinuation<Void, Never>] {
            defer { waiting = [:] }
            return Array(waiting.values)
        }
    }

    private let session = Mutex(State())
    private let retryLock = Mutex<Void>(())
    private let retries: ContentRetryStore?

    package init(retries: ContentRetryStore? = .application) {
        self.retries = retries
    }

    /// Synthetic examples have no durable operations. Each new instance
    /// starts locked and cannot read, write or purge the app's retry store.
    package static func inMemory() -> PaeoniaEncryption { PaeoniaEncryption(retries: nil) }

    /// A lock ends all in-flight access, even if the same installation is
    /// unlocked a moment later. Polling the same directory leaves it intact.
    package var accessGeneration: UInt64 { session.withLock { $0.generation } }
    package var isOffline: Bool { session.withLock { $0.offline } }

    /// From the start of a sign-out until its purge, a directory refresh must
    /// not list this installation again. A failed sign-out cancels it.
    package var isSigningOut: Bool { session.withLock { $0.signingOut } }
    package func beginSignOut() { session.withLock { $0.signingOut = true } }
    package func cancelSignOut() { session.withLock { $0.signingOut = false } }

    package func install(_ keys: EncryptionSession) {
        install(keys, offline: false, confirming: false)
    }

    /// With `confirming`, calls that need the server's approval wait for the check
    /// (`waitUntilConfirmed`) instead of failing. End it with `install`, `lock` or `stopConfirming`.
    package func installOffline(_ keys: EncryptionSession, confirming: Bool = false) {
        install(keys, offline: true, confirming: confirming)
    }

    private func install(_ keys: EncryptionSession, offline: Bool, confirming: Bool) {
        let waiting = session.withLock {
            // The check approved the keys that are already open, so reads and waiting calls go on.
            let changed = $0.keys?.identity != keys.identity || $0.keys?.archiveID != keys.archiveID
            let approved = $0.confirming && !offline
            if offline || changed { $0.confirmationID = confirming ? UUID() : nil }
            if changed || $0.keys?.historyRevision != keys.historyRevision || ($0.offline != offline && !approved) {
                $0.generation &+= 1
            }
            $0.offline = offline
            $0.keys = keys
            return $0.takeWaiters()
        }
        waiting.forEach { $0.resume() }
    }

    package func lock() {
        let waiting = session.withLock {
            $0.generation &+= 1
            $0.keys = nil
            $0.confirmationID = nil
            $0.offline = false
            return $0.takeWaiters()
        }
        waiting.forEach { $0.resume() }
    }

    package var isConfirming: Bool { pendingConfirmation != nil }
    package var pendingConfirmation: UUID? { session.withLock { $0.confirming ? $0.confirmationID : nil } }

    /// A lock also wakes the callers. They must never start under a different sign-in.
    package func confirmedGeneration(for check: UUID) async throws -> UInt64 {
        await waitUntilConfirmed()
        return try session.withLock {
            guard !$0.offline else { throw ContentProtectionError.locked }
            guard $0.confirmationID == check else { throw ContentProtectionError.revoked }
            return $0.generation
        }
    }

    /// The check could not reach the server. The keys stay open for reading only.
    package func stopConfirming() {
        session.withLock {
            if $0.confirming { $0.confirmationID = nil }
            return $0.takeWaiters()
        }.forEach { $0.resume() }
    }

    /// Returns at once unless a check of already open keys is running. The caller still checks its
    /// access afterwards, because the check can lock the keys or leave them offline.
    package func waitUntilConfirmed() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let waits = session.withLock {
                    guard $0.confirming, !Task.isCancelled else { return false }
                    $0.waiting[id] = continuation
                    return true
                }
                if !waits { continuation.resume() }
            }
        } onCancel: {
            session.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
        }
    }

    package func purge() throws {
        lock()
        cancelSignOut()
        try retryLock.withLock { _ in try retries?.removeAll() }
    }
}

nonisolated extension PaeoniaEncryption {
    package func forgetLatest(_ kind: String, object: String) throws {
        try retryLock.withLock { _ in
            try withKeys { try retries?.forgetLatest(kind, object: object, author: $0.identity.userID) }
        }
    }

    package func forgetStopped(
        _ operations: Set<UUID>, keeping kept: Set<UUID> = [], for identity: EncryptionIdentity
    ) throws {
        try retryLock.withLock { _ in
            guard try requireIdentity() == identity else { throw ContentProtectionError.revoked }
            try retries?.removeStopped(operations, keeping: kept, author: identity.userID)
        }
    }

    package func invitationOwner(_ user: UUID, online: Bool) throws -> String {
        try withKeys(online: online) { keys in
            guard keys.identity.userID == user, keys.identity.partnerID == nil,
                  let hash = keys.invitationOwnerHash else { throw ContentProtectionError.wrongContext }
            return hash
        }
    }

    package func invitationRegistration(_ id: UUID, owner: UUID) throws -> TypedInvitation.RegistrationRequest {
        try withKeys(online: true) { keys in
            let me = keys.identity
            guard me.userID == owner, me.partnerID == nil, keys.invitationOwnerHash != nil else {
                throw ContentProtectionError.wrongContext
            }
            let message = ["typed-register1", id.encryptionID, me.deviceID.encryptionID].joined(separator: ".")
            return try TypedInvitation.RegistrationRequest(
                inviteID: id, deviceID: me.deviceID, signature: message.signed(by: keys.signingKey)
            )
        }
    }

    package func requireIdentity() throws -> EncryptionIdentity {
        try withKeys { $0.identity }
    }

    package func requireOnlineIdentity() throws -> EncryptionIdentity {
        try withKeys(online: true) { $0.identity }
    }

    /// After an installation has been retired it can still possess the key
    /// for an earlier message. Only current installations get newly released
    /// envelopes. Sign the read separately from any durable operation bytes.
    package func readerProof(for path: String) throws -> String? {
        guard Self.readerRoutes.contains(path),
              session.withLock({ $0.keys?.hasReplacedKeys == true }) else { return nil }
        return try withKeys(online: true) { keys in
            let me = keys.identity
            let fields = [
                "read1", me.userID.encryptionID, keys.archiveID.encryptionID, me.deviceID.encryptionID,
                me.coupleID?.encryptionID ?? "-", me.epochID?.encryptionID ?? "-", path
            ]
            let header = fields.joined(separator: ".")
            let signature = try keys.signingKey.signature(for: Data(header.utf8)).rawRepresentation
            return header + "." + signature.base64EncodedString()
        }
    }

    /// This installation's signed sign-out, made while its keys are open.
    package func signOutStatement() throws -> InstallationPresence {
        try withKeys { keys in
            try InstallationPresence(
                .signedOut, user: keys.identity.userID, archive: keys.archiveID,
                device: keys.identity.deviceID, key: keys.signingKey
            )
        }
    }

    /// Decoding can run off the main actor for a while. Check again at
    /// delivery, before updating negotiation state or the replay window.
    package func requireLiveSender(_ device: UUID, for recipient: EncryptionIdentity) throws {
        try withKeys(online: true) { keys in
            guard keys.identity == recipient, recipient.epochID != nil,
                  let sender = keys.signers[device], sender.author == recipient.partnerID,
                  !sender.retired else { throw ContentProtectionError.revoked }
        }
    }

    /// `operation` names the write that owns the bytes when several writes seal for one binding.
    package func sealText(_ text: String, for binding: ContentBinding, operation: UUID? = nil) throws -> String {
        try seal(Data(text.utf8), for: binding, operation: operation)
    }

    package func seal(_ data: Data, for binding: ContentBinding, operation: UUID? = nil) throws -> String {
        try seal(data, for: binding, grant: false, operation: operation)
    }

    /// A verified read of a still-pending personal gift authorizes a new
    /// grant for this epoch. It cannot authorize resending a queued draft.
    func sealGrant(_ data: Data, for binding: ContentBinding) throws -> String {
        guard binding.audience != .personal else { throw ContentProtectionError.wrongContext }
        return try seal(data, for: binding, grant: true)
    }

    func sealGrantText(_ value: String, for binding: ContentBinding) throws -> String {
        try sealGrant(Data(value.utf8), for: binding)
    }

    private func seal(
        _ data: Data, for binding: ContentBinding, grant: Bool, operation: UUID? = nil
    ) throws -> String {
        try retryLock.withLock { _ in
            try withKeys(online: true) { keys in
                let header = try SealedContentHeader(identity: keys.identity, archive: keys.archiveID, binding: binding)
                guard let retries else { return try ContentCipher.seal(data, header: header, using: keys) }
                return try retries.seal(
                    data, header: header, using: keys, grant: grant, operation: operation
                ) { url, mac in
                    ContentRetryBatch.current?.remember(url) { [self] in
                        retryLock.withLock { _ in try? retries.remove(url, matching: mac) }
                    }
                }
            }
        }
    }

    package func sealEphemeral(_ data: Data, for binding: ContentBinding) throws -> String {
        try withKeys(online: true) { keys in
            let header = try SealedContentHeader(identity: keys.identity, archive: keys.archiveID, binding: binding)
            return try ContentCipher.seal(data, header: header, using: keys)
        }
    }

    package func inspect(_ value: String) throws -> SealedContentHeader {
        try ContentCipher.inspect(value)
    }

    package func openText(_ value: String, for binding: ContentBinding, author: UUID? = nil) throws -> String {
        let data = try open(value, for: binding, author: author)
        guard let text = String(data: data, encoding: .utf8) else { throw ContentProtectionError.malformed }
        return text
    }

    package func open(_ value: String, for binding: ContentBinding, author: UUID? = nil) throws -> Data {
        let cipher = try ContentCipher(value)
        guard cipher.header.binding == binding, author == nil || cipher.header.author == author else {
            throw ContentProtectionError.wrongContext
        }
        return try withKeys { try cipher.open(using: $0) }
    }

    /// The signed header is the placement claim. The original epoch key may
    /// be gone even though a later edit of the same message can be read.
    func verifyChatSend(_ proof: ContentCipher, object: String, author: UUID) throws {
        try withKeys { keys in
            let identity = keys.identity
            let header = proof.header
            guard identity.coupleID != nil, header.couple == identity.coupleID,
                  author == identity.userID || author == identity.partnerID, header.author == author,
                  header.binding == ContentBinding("thread_send", object: object, revision: header.binding.revision)
            else { throw ContentProtectionError.wrongContext }
            try proof.verify(using: keys)
        }
    }

    package func openForExport(_ value: String, requester: UUID) throws -> Data {
        let cipher = try ContentCipher(value)
        return try withKeys(online: true) { try cipher.openForExport(using: $0, requester: requester) }
    }

    package func authenticationCode(_ data: Data, domain: String) throws -> String {
        try withKeys(online: true) { keys in
            guard let epoch = keys.identity.epochID else { throw ContentProtectionError.unverified }
            let secret = try keys.relationshipKey(for: epoch)
            let key = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: secret,
                info: Data(("paeonia.mac.1." + domain).utf8), outputByteCount: 32
            )
            let code = HMAC<SHA256>.authenticationCode(for: data, using: key)
            return code.map { String(format: "%02x", $0) }.joined()
        }
    }

    package func guideRequest(
        _ channel: PartnerCheckChannel, method: PartnerCheckChoice
    ) throws -> PartnerCheckChannel.Command {
        try withKeys(online: true) { try channel.command(for: method, session: $0) }
    }

    package func dismissGuide(_ channel: PartnerCheckChannel, id: UUID) throws -> PartnerCheckChannel.Command {
        try withKeys(online: true) { try channel.dismiss(id, session: $0) }
    }

    package func openGuide(
        _ channel: PartnerCheckChannel, choice: PartnerCheckChannel.Choice
    ) throws -> PartnerCheckChoice {
        try withKeys(online: true) { try channel.received(choice, session: $0) }
    }

    private func withKeys<T>(online: Bool = false, _ body: (EncryptionSession) throws -> T) throws -> T {
        // Never hold up a live read, identity check or lock on a file write.
        // Discard any result concurrent with revocation, even after re-login.
        let snapshot = session.withLock { $0 }
        guard let keys = snapshot.keys, !online || !snapshot.offline else { throw ContentProtectionError.locked }
        if let expected = Self.pendingIdentity, expected != keys.identity {
            throw ContentProtectionError.revoked
        }
        let result = try body(keys)
        guard session.withLock({ $0.generation == snapshot.generation }) else { throw ContentProtectionError.revoked }
        return result
    }
}

extension PaeoniaEncryption {
    // Checked against the public argument inventory in check-encryption-coverage.mjs.
    nonisolated static let readerRoutes: Set<String> = [
        "appPresence:create_presence_live_ticket",
        "boardGames:ensure_board_game",
        "boardGames:get_board_game_history",
        "boardGames:get_board_game_marks",
        "boardGames:get_board_games",
        "boardGames:make_move",
        "boardGames:set_board_game_mark",
        "boardGames:start_rematch",
        "callPlans:get_call_plans",
        "callPlans:save_call_plan",
        "callPlans:skip_call_plan",
        "calls:create_call_live_ticket",
        "consensio:ensure_consensio_game",
        "consensio:get_consensio",
        "consensio:get_consensio_history",
        "consensio:guess_consensio_spot",
        "consensio:mark_consensio_reveal_seen",
        "consensio:place_consensio_spot",
        "countdowns:get_countdowns",
        "countdowns:save_countdown",
        "daily:get_daily_answer_history_details",
        "daily:get_daily_challenge_snapshot",
        "daily:get_daily_questions_history",
        "daily:get_today_daily_challenge_snapshot",
        "daily:shuffle_daily_question_snapshot",
        "daily:start_daily_challenge_snapshot",
        "daily:submit_daily_answer",
        "dailyQuestionChat:get_daily_question_chat",
        "drawAndGuess:ensure_draw_and_guess_game",
        "drawAndGuess:get_draw_and_guess",
        "drawAndGuess:get_draw_and_guess_history",
        "drawAndGuess:get_draw_and_guess_history_round",
        "drawAndGuess:get_draw_and_guess_records",
        "drawAndGuess:give_up_round",
        "drawAndGuess:mark_round_result_seen",
        "drawAndGuess:mark_round_seen",
        "drawAndGuess:pick_draw_word",
        "drawAndGuess:reopen_drawing",
        "drawAndGuess:submit_drawing",
        "drawAndGuess:submit_guess",
        "encryptionHistory:released_page",
        "exquisiteCorpse:ensure_exquisite_corpse_game",
        "exquisiteCorpse:get_exquisite_corpse",
        "exquisiteCorpse:get_exquisite_corpse_figure",
        "exquisiteCorpse:get_exquisite_corpse_history",
        "exquisiteCorpse:mark_exquisite_corpse_reveal_seen",
        "exquisiteCorpse:submit_exquisite_corpse_part",
        "favorites:get_favorite_summaries",
        "firstDay:get_first_day_draft",
        "firstDay:get_paired_first_day_target",
        "firstDay:get_pending_first_day_answer",
        "firstDay:grant_first_day_answer",
        "firstDay:save_first_day_answer",
        "firstDay:save_first_day_drawing",
        "firstDay:start_first_day_draft",
        "gameConversations:get_game_chat_timeline",
        "gameConversations:get_game_conversation",
        "games:create_game_live_ticket",
        "guessMySpot:ensure_guess_my_spot_game",
        "guessMySpot:get_guess_my_spot",
        "guessMySpot:get_guess_my_spot_history",
        "guessMySpot:mark_guess_my_spot_reveal_seen",
        "guessMySpot:score_guess_my_spot_round",
        "guessMySpot:send_guess_my_spot_photo",
        "guessMySpot:submit_guess_my_spot_guess",
        "letters:edit_letter",
        "letters:get_letters",
        "letters:get_older_letters",
        "letters:open_letter",
        "letters:send_letter",
        "lookBack:get_look_back",
        "media:get_media_signed_url",
        "memories:get_memories",
        "memories:get_memory",
        "mindMeld:count_mind_meld_round",
        "mindMeld:get_mind_meld",
        "mindMeld:get_mind_meld_history",
        "mindMeld:lock_mind_meld_word",
        "mindMeld:mark_mind_meld_end_seen",
        "mindMeld:mark_mind_meld_reveal_seen",
        "mindMeld:restart_mind_meld",
        "mindMeld:start_mind_meld_game",
        "piccante:bite_piccante_chocolate",
        "piccante:choose_piccante_size",
        "piccante:ensure_piccante_game",
        "piccante:get_piccante",
        "piccante:get_piccante_result",
        "piccante:hide_piccante_chili",
        "piccante:mark_piccante_result_seen",
        "piccante:resolve_piccante_bite",
        "piccante:sniff_piccante_chocolate",
        "piccante:start_piccante_rematch",
        "reactions:get_reactions",
        "recap:get_recap_moments",
        "reports:get_report_evidence_source",
        "stories:get_stories",
        "storyChain:add_story_line",
        "storyChain:ensure_story_chain_game",
        "storyChain:get_story_chain",
        "storyChain:get_story_chain_history",
        "storyChain:get_story_chain_story",
        "storyChain:mark_story_seen",
        "storyChain:name_story",
        "storyChain:start_story",
        "threads:act_on_view_once_message",
        "threads:get_conversation_threads",
        "threads:get_thread_messages",
        "topics:get_topic",
        "topics:submit_topic_answer",
        "visits:get_visits",
        "visits:save_together_item",
        "visits:save_visit",
        "visits:set_together_item_done",
        "widget:create_widget_live_ticket",
        "widget:get_widget_canvas",
        "widget:get_widget_drawing_revisions",
    ]
}
