import Foundation

nonisolated extension PaeoniaConvexClient {
    /// Called after partner verification, including on reconnect. Keep the owner-only envelope
    /// intact until the HTTP request can authenticate and re-seal it for the original question.
    ///
    /// The service says which saved answer is waiting. `replaced` names the ones this phone
    /// saved over, and one of those is never shared: the person took it back.
    package func grantFirstDayAnswer(
        replaced: @MainActor @Sendable (_ owner: UUID) -> Set<UUID> = { _ in [] }
    ) async throws {
        let identity = try encryption.requireIdentity()
        guard let epoch = identity.epochID, identity.partnerID != nil, identity.coupleID != nil else {
            throw ContentProtectionError.unverified
        }
        try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            try Task.checkCancellation()
            let result: PendingFirstDayAnswer? = try await query("firstDay:get_pending_first_day_answer")
            guard let pending = result else { return }
            guard await !replaced(identity.userID).contains(pending.revision) else {
                throw ContentProtectionError.wrongContext
            }
            try Task.checkCancellation()
            guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
            try await mutation("firstDay:grant_first_day_answer", args: [
                "p_couple_id": pending.coupleID.encryptionID,
                "p_partner_user_id": pending.partnerID.encryptionID,
                "p_instance_id": pending.instanceID.encryptionID,
                "p_answer_id": pending.answerID.encryptionID,
                "p_answer_revision": pending.revision.encryptionID,
                "p_text": pending.envelope,
                "p_question_version_id": pending.versionID.encryptionID,
                "p_expected_epoch": epoch.encryptionID,
            ])
        }
    }

    private struct PendingFirstDayAnswer: Decodable {
        let coupleID: UUID
        let partnerID: UUID
        let instanceID: UUID
        let answerID: UUID
        let revision: UUID
        let versionID: UUID
        let envelope: String

        enum CodingKeys: String, CodingKey {
            case coupleID = "couple_id"
            case partnerID = "partner_user_id"
            case instanceID = "instance_id"
            case answerID = "answer_id"
            case revision = "answer_revision"
            case versionID = "question_version_id"
            case envelope = "answer_text"
        }
    }
}
