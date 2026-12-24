import Foundation

/// Only the installation which displayed or accepted the whole code has
/// these bytes. Public attempt records survive removal of the private part.
package nonisolated struct TypedInvitationStore: Sendable {
    private static let secret = "typed-secret1."
    private static let inbox = "typed-inbox1."
    private static let record = "typed-attempt1."
    package let store: EncryptionInvitationStore

    package init(store: EncryptionInvitationStore) {
        self.store = store
    }

    private var attempts: EncryptionInvitationStore { .init(store.storage.typedInvitationAttempts) }

    package static func key(for id: UUID) -> String { secret + id.encryptionID }
    static func inboxKey(for id: UUID) -> String { inbox + id.encryptionID }
    package static func isBearer(_ key: String) -> Bool { key.hasPrefix(secret) || key.hasPrefix(inbox) }
    package static func isRecord(_ key: String) -> Bool { isBearer(key) || key.hasPrefix(record) }

    private struct Inbox: Codable {
        let code: TypedInvitation.Code
        let expiresAt: Date
    }

    private struct Lifetime: Decodable { let retireAt: Date }

    package static func expired(_ data: Data, key: String) throws -> Bool {
        if key.hasPrefix(inbox) { return try JSONDecoder().decode(Inbox.self, from: data).expiresAt <= .now }
        if key.hasPrefix(secret) {
            return try JSONDecoder().decode(TypedInvitation.self, from: data).binding.expiresAt <= .now
        }
        return try JSONDecoder().decode(Lifetime.self, from: data).retireAt <= .now
    }

    package func capture(_ code: TypedInvitation.Code) throws -> UUID {
        try store.sweep()
        let keys = try store.storage.names(synchronized: false).filter(EncryptionInvitationStore.isBearer)
        guard keys.count < 16 else { throw ContentProtectionError.unverified }
        let ref = UUID()
        let inbox = Inbox(code: code, expiresAt: Date.now.addingTimeInterval(32 * 86_400))
        try store.save(inbox, name: Self.inbox + ref.encryptionID)
        return ref
    }

    package func incoming(_ reference: UUID) throws -> TypedInvitation.Code {
        guard let data = try store.storage.read(Self.inbox + reference.encryptionID, synchronized: false) else {
            throw ContentProtectionError.missingKey
        }
        let value = try JSONDecoder().decode(Inbox.self, from: data)
        guard value.expiresAt > .now else { throw ContentProtectionError.expired }
        try value.code.check()
        return value.code
    }

    package func issue(_ binding: TypedInvitation.Binding, locator: String) throws -> TypedInvitation.Code {
        guard binding.role == .inviter else { throw ContentProtectionError.wrongContext }
        if let existing = try read(binding.invite) {
            guard existing.binding == binding, existing.code.locator == locator else {
                throw ContentProtectionError.staleRevision
            }
            return existing.code
        }
        let code = try TypedInvitation.Code.issue(for: locator)
        try install(code, binding: binding)
        return code
    }

    package func stage(_ code: TypedInvitation.Code, binding: TypedInvitation.Binding) throws {
        guard binding.role == .joiner else { throw ContentProtectionError.wrongContext }
        if let existing = try read(binding.invite) {
            guard existing.binding == binding, existing.code.display == code.display else {
                throw ContentProtectionError.conflictingRevision
            }
            return
        }
        try install(code, binding: binding)
    }

    private func install(_ code: TypedInvitation.Code, binding: TypedInvitation.Binding) throws {
        try code.check()
        try store.sweep()
        try attempts.sweep()
        guard try store.claim(binding.invite) == nil,
              try attempts.storage.read(record(code, "bind"), synchronized: false) == nil else {
            throw ContentProtectionError.staleRevision
        }
        try store.save(TypedInvitation(code: code, binding: binding), name: Self.key(for: binding.invite))
    }

    package func read(_ id: UUID) throws -> TypedInvitation? {
        guard let data = try store.storage.read(Self.key(for: id), synchronized: false) else { return nil }
        let result = try JSONDecoder().decode(TypedInvitation.self, from: data)
        guard result.binding.invite == id, result.binding.expiresAt > .now,
              result.session.count == 16, result.randomness.count == 64 else {
            throw ContentProtectionError.staleRevision
        }
        try result.code.check()
        return result
    }

    /// The key is local to the public locator, independent of any new
    /// accounts, devices or session ids a dishonest directory can present.
    /// There is no digest of the short password, even in a record name.
    private func record(_ code: TypedInvitation.Code, _ stage: String) -> String {
        Self.record + stage + "." + code.locator.transcriptHash
    }

    private struct Bound: Codable {
        let instance: UUID
        let context: Data
        let peerPacket: Data?
        let retireAt: Date
    }

    private enum Stage: String {
        case bind, peer, finish

        func successors(_ role: TypedInvitation.Role) -> [String] {
            switch self {
            case .bind: ["offer", "peer", "reply", "finish", "confirmation", "fail"]
            case .peer: role == .joiner ? ["confirmation", "fail"] : ["reply", "finish", "fail"]
            case .finish: ["fail"]
            }
        }
    }

    package func bind(_ invitation: TypedInvitation, context: Data, peer: Data? = nil, final: Bool = false) throws {
        let commitment = Bound(
            instance: invitation.instance, context: context, peerPacket: peer, retireAt: invitation.retireAt
        )
        let stage: Stage = final ? .finish : (peer == nil ? .bind : .peer)
        // Only the instance and public context commitment span accounts.
        // A second owner may already have staged the same locator elsewhere
        // in this installation, so enforce exclusivity here as well as on entry.
        let destination = peer == nil ? attempts : store
        let key = record(invitation.code, stage.rawValue)
        if try destination.storage.read(key, synchronized: false) == nil {
            // A gap before an already signed result is damage, not a first attempt.
            let saved = Set(try store.storage.names(synchronized: false))
            let later = stage.successors(invitation.binding.role)
            guard !later.contains(where: { saved.contains(record(invitation.code, $0)) }),
                  try store.claim(invitation.binding.invite) == nil else {
                throw ContentProtectionError.conflictingRevision
            }
        }
        try destination.save(commitment, name: key)
    }

    private struct Sent: Codable {
        let message: TypedInvitation.Message
        let retireAt: Date
    }

    func reportedFailure(_ invitation: TypedInvitation) throws -> Bool {
        let key = record(invitation.code, TypedInvitation.Message.Step.fail.rawValue)
        return try store.storage.read(key, synchronized: false) != nil
    }

    /// ECDSA signatures are randomized. Reserve the complete request before
    /// it can leave the phone so even a lost reply replays identical bytes.
    package func reserve(
        _ command: TypedInvitation.Message, invitation: TypedInvitation
    ) throws -> TypedInvitation.Message {
        let key = record(invitation.code, command.step.rawValue)
        if let data = try store.storage.read(key, synchronized: false) {
            let previous = try JSONDecoder().decode(Sent.self, from: data)
            guard previous.message.transcript == command.transcript else {
                throw ContentProtectionError.conflictingRevision
            }
            return previous.message
        }
        try store.save(Sent(message: command, retireAt: invitation.retireAt), name: key)
        return command
    }
}
