import Foundation

/// The original destination goes in local queue metadata. The payload and every
/// operation ID inside it must survive an upgrade, a lock and a retry byte for byte.
nonisolated struct PendingSyncScope {
    let name: String
    let coupleID: UUID?

    init(name: String, coupleID: UUID?) {
        self.name = name
        self.coupleID = coupleID
    }

    init(stored: String) {
        let fields = stored.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        if fields.count == 3, fields[0] == "couple", let id = UUID(uuidString: String(fields[1])) {
            self.init(name: String(fields[2]), coupleID: id)
        } else {
            self.init(name: stored, coupleID: nil)
        }
    }

    var stored: String {
        guard let coupleID else { return name }
        return "couple/\(coupleID.uuidString)/\(name)"
    }
}

/// The server refused a try because the couple has no subscription. The write waits for it to come back.
nonisolated struct SubscriptionEnded: Error {}

/// Only the app's live drain talks to the signed-in account. Tests and developer
/// scenarios can supply an isolated identity or run entirely local handlers.
nonisolated struct PendingSyncAccess: Sendable {
    let identify: @Sendable () throws -> EncryptionIdentity

    static let live = PendingSyncAccess { try PaeoniaEncryption.shared.requireOnlineIdentity() }

    static var currentIdentity: EncryptionIdentity? {
        PaeoniaEncryption.pendingIdentity ?? (try? live.identify())
    }

    func authorize(_ operation: PendingSyncOperationSnapshot, in session: SyncSession) throws -> EncryptionIdentity? {
        guard session.userID == operation.ownerUserID else { throw ContentProtectionError.revoked }
        if operation.locationWithdrawal(in: session) != nil {
            return try withdrawalIdentity(in: session)
        }
        let identity = try identify()
        guard identity.userID == operation.ownerUserID else { throw ContentProtectionError.revoked }
        // Wait before claiming a future-dated draft. A claim would make its
        // next try look like a delivery whose reply was lost.
        if operation.operation.isFutureDated, !operation.hasBeenAttempted {
            throw ContentProtectionError.staleRevision
        }
        // The inviter picks this date before there is a relationship.
        if operation.operationKind == .setFirstDayStartedOn {
            guard session.relationshipCoupleID == identity.coupleID,
                  operation.coupleID == nil || operation.coupleID == identity.coupleID
            else { throw ContentProtectionError.unverified }
            return identity
        }
        guard let couple = session.activeCoupleID, couple == session.relationshipCoupleID,
              couple == identity.coupleID, identity.epochID != nil, identity.partnerID != nil else {
            throw ContentProtectionError.unverified
        }

        // Legacy queues have no destination prefix. A payload or its uploads can
        // prove which couple it was for. Never infer that from today's login.
        guard try operation.belongs(to: couple) else { throw ContentProtectionError.unverified }
        return identity
    }

    /// Consent can be withdrawn even at the paywall. The server checks the
    /// original owner and couple on this one mutation when the keys are locked.
    private func withdrawalIdentity(in session: SyncSession) throws -> EncryptionIdentity? {
        do {
            let identity = try identify()
            guard identity.userID == session.userID,
                  identity.coupleID == nil || identity.coupleID == session.relationshipCoupleID
            else { throw ContentProtectionError.revoked }
            return identity
        } catch ContentProtectionError.locked {
            return nil
        }
    }

    func validate(_ expected: EncryptionIdentity?) throws {
        try Task.checkCancellation()
        do {
            guard try identify() == expected else { throw ContentProtectionError.revoked }
        } catch ContentProtectionError.locked where expected == nil {
            return
        }
    }

    static func waitsForAccess(_ error: any Error) -> Bool {
        // A missing token for an active Clerk session must preserve the queued
        // operation just as a lost sign-in does.
        if error is RotationRequired || (error as? URLError)?.code == .cannotLoadFromNetwork { return true }
        if let protection = error as? ContentProtectionError {
            switch protection {
            case .locked, .missingKey, .unverified, .revoked, .staleRevision:
                return true
            case .malformed, .wrongContext, .invalidSignature, .conflictingRevision, .expired:
                return false
            }
        }
        guard let convex = error as? PaeoniaConvexError else { return false }
        switch convex {
        case .notAuthenticated, .http(status: 401, _):
            return true
        case let .server(PaeoniaConvexError.accessDeniedCode, message):
            return message == "authenticated user required" || message == "verified encryption required"
        default:
            return false
        }
    }
}

extension PendingSyncOperationSnapshot {
    /// A pending edit also feeds the screen before the server accepts it.
    /// A previous relationship's work must never overlay the current one.
    nonisolated func isVisible(to identity: EncryptionIdentity?) -> Bool {
        guard let identity else { return true }
        guard identity.userID == ownerUserID else { return false }
        if operationKind == .setFirstDayStartedOn { return coupleID == nil || coupleID == identity.coupleID }
        guard let couple = identity.coupleID else { return false }
        return (try? belongs(to: couple)) == true
    }

    nonisolated func locationWithdrawal(in session: SyncSession) -> LocationSharingOperationPayload? {
        guard ownerUserID == session.userID, operationKind == .updateLocationSharingPreference,
              let current = session.relationshipCoupleID,
              session.activeCoupleID == nil || session.activeCoupleID == current,
              coupleID == nil || coupleID == current,
              let requestData,
              var choice = try? JSONDecoder().decode(LocationSharingOperationPayload.self, from: requestData),
              choice.coupleID == current, !choice.isEnabled, choice.consentVersion == nil, choice.pausedUntil == nil
        else { return nil }
        // The choice on screen only matters to one queued behind this, and that one waits for the lock.
        choice.seen = nil
        return choice
    }
}

private extension PendingSyncOperationSnapshot {
    /// Read just the IDs. A story's destination lives on its upload. Memories can
    /// carry several uploads, each of which must agree before the first is sent.
    nonisolated struct Payload: Decodable {
        struct Upload: Decodable {
            let coupleID: UUID?
        }
        let coupleID: UUID?
        let upload: Upload?
        let uploads: [Upload]?
    }

    nonisolated func belongs(to couple: UUID) throws -> Bool {
        if let coupleID, coupleID != couple { return false }
        guard let requestData else { return coupleID == couple }
        let decoder = JSONDecoder()
        let payload = try decoder.decodeQueuedPayload(Payload.self, from: requestData)
        var ids = Set([coupleID, payload.coupleID, payload.upload?.coupleID].compactMap { $0 })
        if let uploads = payload.uploads { ids.formUnion(uploads.compactMap(\.coupleID)) }
        if operationKind == .submitDailyAnswer, payload.coupleID == nil {
            let answer = try decoder.decodeQueuedPayload(DailySubmitAnswerOperationPayload.self, from: requestData)
            if let question = answer.topicQuestionID {
                guard TopicInstanceID.make(coupleID: couple, questionID: question) == answer.instanceID else {
                    return false
                }
                ids.insert(couple)
            }
            switch answer.content {
            case let .media(media), let .textAndMedia(_, media): ids.insert(media.coupleID)
            default: break
            }
        }
        return ids == [couple]
    }
}

nonisolated extension PendingSyncOperationPersisting {
    func waitForAccess(
        _ operation: PendingSyncOperationSnapshot, afterSending: Bool, subscriptionEnded: Bool = false,
        policy: PendingSyncOperationRetryPolicy
    ) async throws {
        let now = Date()
        try await markRetryableFailure(
            clientOperationID: operation.operation.id,
            failure: .awaitingAccess(afterSending: afterSending, subscriptionEnded: subscriptionEnded),
            nextRetryAt: policy.nextAccessRetryDate(attemptNumber: operation.attemptCount + 1, now: now),
            at: now
        )
    }
}
