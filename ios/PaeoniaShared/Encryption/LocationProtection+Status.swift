import Foundation

nonisolated extension LocationProtection {
    private static func batteryBinding(_ owner: UUID, _ device: Any?, _ reported: Any?) throws -> ContentBinding {
        guard let device = device as? String, device == "phone" || device == "pad" else {
            throw ContentProtectionError.malformed
        }
        return try ContentBinding(
            "member_battery", object: owner.encryptionID, revision: "\(milliseconds(reported)):\(device)"
        )
    }

    private static func batteryFields(_ row: Row, prefix: String) throws -> Row {
        let level = try number(row[prefix + "level"], in: 0...100)
        guard level.rounded() == level else { throw ContentProtectionError.malformed }
        return ["level": Int(level), "charging": try flag(row[prefix + "charging"])]
    }

    static func protectBattery(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let me = try expectedIdentity(&args, encryption)
        let binding = try batteryBinding(me.userID, args["p_device"], args["p_reported_at"])
        let contents = try padded(batteryFields(args, prefix: "p_"), bytes: 64)
        // A lost battery report is replaced with a new reading on the next wake.
        let wire = try encryption.sealEphemeral(contents, for: binding)
        guard try me == encryption.requireIdentity() else { throw ContentProtectionError.revoked }
        args = [
            "p_sealed_battery": wire, "p_device": args["p_device"] ?? NSNull(),
            "p_reported_at": args["p_reported_at"] ?? NSNull()
        ]
    }

    private static func battery(_ raw: Row, author: UUID, encryption: PaeoniaEncryption) throws -> Row {
        let binding = try batteryBinding(author, raw["device"], raw["reported_at"])
        let fields = try open(raw["value"], binding: binding, author: author, bytes: 64, encryption: encryption)
        var result = try batteryFields(fields, prefix: "")
        result["reported_at"] = raw["reported_at"]
        return result
    }

    private static let audible = "1970-01-01T00:00:00.000Z"
    private static let indefinite = "9999-12-31T23:59:59.999Z"

    private static func quietThrough(_ fields: Row, setAt: Int64) throws -> String {
        guard let source = fields["source"] as? String, source == "manual" || source == "focus" else {
            throw ContentProtectionError.malformed
        }
        let busy = try flag(fields["busy"])
        if absent(fields["busy_until"]) { return busy ? indefinite : audible }
        guard busy, let end = fields["busy_until"] as? String,
              try (1...93_600_000).contains(milliseconds(end) - setAt) else {
            throw ContentProtectionError.malformed
        }
        return end
    }

    private static func talkBinding(_ owner: UUID, setAt: Int64, quiet: String) throws -> ContentBinding {
        try ContentBinding("member_talk", object: owner.encryptionID, revision: "\(setAt):\(milliseconds(quiet))")
    }

    static func protectTalk(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let me = try expectedIdentity(&args, encryption)
        let setAt = try milliseconds(args["p_set_at"])
        let fields: Row = [
            "busy": try flag(args["p_busy"]), "busy_until": args["p_until"] ?? NSNull(),
            "source": args["p_source"] ?? NSNull()
        ]
        let quiet = try quietThrough(fields, setAt: setAt)
        let binding = try talkBinding(me.userID, setAt: setAt, quiet: quiet)
        let sealed = try encryption.seal(padded(fields, bytes: 128), for: binding)
        guard try me == encryption.requireIdentity() else { throw ContentProtectionError.revoked }
        args = [
            "p_sealed_talk": sealed, "p_quiet_through": quiet,
            "p_set_at": args["p_set_at"] ?? NSNull(), "p_expected_set_at": args["p_expected_set_at"] ?? NSNull()
        ]
    }

    private static func talk(_ input: Row, author: UUID, encryption: PaeoniaEncryption) throws -> Row {
        // The server's only clear talk_status field for encrypted users is a null placeholder.
        if let status = input["talk_status"] {
            let placeholder = try row(status)
            guard placeholder.count == 1, placeholder["busy"] is NSNull else { throw ContentProtectionError.malformed }
        }
        guard let value = input["sealed_talk"] else { throw ContentProtectionError.malformed }
        if value is NSNull { return ["busy": false, "busy_until": NSNull()] }
        let raw = try row(value)
        let setAt = try milliseconds(raw["set_at"])
        guard let quiet = raw["quiet_through"] as? String else { throw ContentProtectionError.malformed }
        let binding = try talkBinding(author, setAt: setAt, quiet: quiet)
        let fields = try open(raw["value"], binding: binding, author: author, bytes: 128, encryption: encryption)
        let expected = try quietThrough(fields, setAt: setAt)
        guard try milliseconds(quiet) == milliseconds(expected) else { throw ContentProtectionError.wrongContext }
        var result = fields
        result["set_at"] = raw["set_at"]
        return result
    }

    static func ownTalk(_ input: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let me = try encryption.requireIdentity()
        guard try id(input["user_id"]) == me.userID, try id(input["couple_id"]) == me.coupleID else {
            throw ContentProtectionError.wrongContext
        }
        return try talk(input, author: me.userID, encryption: encryption)
    }

    // The author keeps their signed override after the other person starts over.
    // Only a verified message from another epoch may lack a key here. Never use
    // the push schedule to reconstruct a status the viewer can no longer open.
    private static func partnerTalk(_ input: Row, author: UUID, encryption: PaeoniaEncryption) throws -> Row? {
        do {
            return try talk(input, author: author, encryption: encryption)
        } catch ContentProtectionError.missingKey {
            let raw = try row(input["sealed_talk"])
            guard let current = try encryption.requireIdentity().epochID,
                  let wire = raw["value"] as? String else { throw ContentProtectionError.missingKey }
            let message = try ContentCipher(wire)
            guard let epoch = message.header.epoch, epoch != current else { throw ContentProtectionError.missingKey }
            guard !message.header.imported, message.payload.count == 128 + 28 else {
                throw ContentProtectionError.malformed
            }
            return nil
        }
    }

    static func status(_ input: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let generation = encryption.accessGeneration
        var result = input
        result["talk_status"] = try ownTalk(input, encryption)
        result.removeValue(forKey: "sealed_talk")
        guard !absent(input["partner"]) else { return result }
        var partner = try row(input["partner"])
        let author = try id(partner["user_id"])
        guard try author == encryption.requireIdentity().partnerID,
              absent(partner["battery"]), absent(partner["weather"]) else {
            throw ContentProtectionError.wrongContext
        }
        partner["talk_status"] = try partnerTalk(partner, author: author, encryption: encryption) ?? NSNull()
        partner.removeValue(forKey: "sealed_talk")
        let sealed = partner.removeValue(forKey: "sealed_battery")
        if !absent(sealed) {
            partner["battery"] = try battery(row(sealed), author: author, encryption: encryption)
        }
        guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
        result["partner"] = partner
        return result
    }
}
