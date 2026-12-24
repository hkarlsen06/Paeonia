import Foundation

/// Carry the owner's identity across the HTTP token await. These two fields are local
/// inputs to the verifier, removed before the request leaves this phone.
package nonisolated struct LocationWrite<Body: Encodable & Sendable>: Encodable, Sendable {
    package let body: Body
    package let ownerID: UUID?
    package let coupleID: UUID?

    package init(_ body: Body, ownerID: UUID?, coupleID: UUID?) {
        self.body = body
        self.ownerID = ownerID
        self.coupleID = coupleID
    }

    package init(_ body: Body, identity: EncryptionIdentity?) {
        self.init(body, ownerID: identity?.userID, coupleID: identity?.coupleID)
    }

    private enum CodingKeys: String, CodingKey {
        case ownerID = "p_expected_owner_id"
        case coupleID = "p_expected_couple_id"
    }

    package func encode(to encoder: Encoder) throws {
        try body.encode(to: encoder)
        guard let ownerID else { return }
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(ownerID, forKey: .ownerID)
        try fields.encode(coupleID, forKey: .coupleID)
    }
}

nonisolated extension LocationProtection {
    package static func expectedIdentity(
        _ args: inout Row, _ encryption: PaeoniaEncryption
    ) throws -> EncryptionIdentity {
        let me = try encryption.requireIdentity()
        guard try id(args.removeValue(forKey: "p_expected_owner_id")) == me.userID,
              try id(args.removeValue(forKey: "p_expected_couple_id")) == me.coupleID else {
            throw ContentProtectionError.wrongContext
        }
        return me
    }

    /// Approving one exact action never authorizes an opt-in to another. A signed empty value
    /// authenticates the intent without adding a fourth long-lived member status.
    private static func approve(
        _ args: inout Row, kind: String, fields: [String], encryption: PaeoniaEncryption
    ) throws {
        let me = try expectedIdentity(&args, encryption)
        if kind != "member_battery_consent" {
            guard try id(args["p_couple_id"]) == me.coupleID else { throw ContentProtectionError.wrongContext }
        }
        let revision = fields.joined(separator: "\n").transcriptHash
        let binding = ContentBinding(kind, object: me.userID.encryptionID, revision: revision)
        args["p_approval"] = try encryption.sealEphemeral(Data(), for: binding)
        guard try me == encryption.requireIdentity() else { throw ContentProtectionError.revoked }
    }

    private static func version(_ value: Any?) throws -> String {
        absent(value) ? "-" : try String(milliseconds(value))
    }

    static func approveSharing(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        // A locked archive and an expired subscription must never prevent taking back consent.
        guard try flag(args["p_is_enabled"]) else {
            // A queued opt-out may run before keys are unlocked. Convex checks
            // that the token still belongs to the person who queued it.
            if args["p_expected_owner_id"] != nil {
                guard try id(args.removeValue(forKey: "p_expected_couple_id")) == id(args["p_couple_id"]) else {
                    throw ContentProtectionError.wrongContext
                }
                let owner = try id(args["p_expected_owner_id"])
                args["p_expected_owner_id"] = owner.encryptionID
            }
            return
        }
        let sequence = try number(args["p_client_sequence"], in: 1...9_007_199_254_740_991)
        guard sequence.rounded() == sequence, let source = args["p_source"] as? String,
              let consent = args["p_consent_version"] as? String else { throw ContentProtectionError.malformed }
        let fields = try [
            id(args["p_client_operation_id"]).encryptionID, id(args["p_client_id"]).encryptionID,
            String(Int64(sequence)), String(milliseconds(args["p_local_created_at"])),
            version(args["p_expected_choice_at"]), version(args["p_paused_until"]), source, consent
        ]
        try approve(&args, kind: "location_consent", fields: fields, encryption: encryption)
    }

    static func approveBackground(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard !absent(args["p_updates_while_closed"]), try flag(args["p_updates_while_closed"]) else { return }
        guard let permission = args["p_permission"] as? String else { throw ContentProtectionError.malformed }
        let fields = try [
            String(milliseconds(args["p_reported_at"])), version(args["p_expected_choice_at"]),
            version(args["p_expected_device_state_at"]), permission
        ]
        try approve(&args, kind: "location_background", fields: fields, encryption: encryption)
    }

    static func approveBattery(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard try flag(args["p_shares"]) else { return }
        let fields = try [String(milliseconds(args["p_choice_at"])), version(args["p_expected_choice_at"])]
        try approve(&args, kind: "member_battery_consent", fields: fields, encryption: encryption)
    }
}
