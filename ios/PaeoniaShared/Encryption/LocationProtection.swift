import Foundation

/// The same authenticated positions feed the map, meeting checks and local weather lookup.
package nonisolated enum LocationProtection {
    package typealias Row = [String: Any]

    package static func handles(_ path: String) -> Bool {
        switch path {
        case "location:update_location_sharing_preference", "location:report_location_device_state",
             "memberStatus:set_shares_battery", "location:update_latest_partner_location",
             "location:get_partner_location_visibility",
             "location:get_meeting_positions", "memberStatus:weather_position", "memberStatus:report_battery",
             "memberStatus:get_partner_status", "memberStatus:get_own_talk_status", "memberStatus:set_talk_status":
            true
        default: false
        }
    }

    package static func protect(path: String, arguments: inout Row, encryption: PaeoniaEncryption) throws {
        switch path {
        case "location:update_location_sharing_preference":
            try approveSharing(&arguments, encryption)
        case "location:report_location_device_state":
            try approveBackground(&arguments, encryption)
        case "memberStatus:set_shares_battery":
            try approveBattery(&arguments, encryption)
        case "location:update_latest_partner_location":
            try protectFix(&arguments, encryption)
        case "memberStatus:report_battery":
            try protectBattery(&arguments, encryption)
        case "memberStatus:set_talk_status":
            try protectTalk(&arguments, encryption)
        default: break
        }
    }

    package static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "location:update_latest_partner_location":
            value = try rows(value).map { try uploaded($0, encryption) }
        case "location:get_partner_location_visibility":
            value = try rows(value).map { try visible($0, encryption) }
        case "location:get_meeting_positions":
            value = try meetingOptions(row(value), encryption)
        case "memberStatus:weather_position":
            value = try weatherPosition(row(value), encryption)
        case "memberStatus:get_partner_status":
            value = try status(row(value), encryption)
        case "memberStatus:get_own_talk_status", "memberStatus:set_talk_status":
            value = try ownTalk(row(value), encryption)
        default: break
        }
    }

    package static func row(_ raw: Any?) throws -> Row {
        guard let value = raw as? Row else { throw ContentProtectionError.malformed }
        return value
    }

    private static func rows(_ raw: Any) throws -> [Row] {
        guard let values = raw as? [Row], values.count <= 1 else { throw ContentProtectionError.malformed }
        return values
    }

    package static func id(_ value: Any?) throws -> UUID {
        guard let text = value as? String, let result = UUID(uuidString: text) else {
            throw ContentProtectionError.malformed
        }
        return result
    }

    package static func milliseconds(_ value: Any?) throws -> Int64 {
        guard let text = value as? String, let date = try? Date(text, strategy: .iso8601) else {
            throw ContentProtectionError.malformed
        }
        return Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    static func absent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    package static func number(_ value: Any?, in range: ClosedRange<Double>) throws -> Double {
        guard let numeric = value as? NSNumber, CFGetTypeID(numeric) != CFBooleanGetTypeID(),
              range.contains(numeric.doubleValue) else { throw ContentProtectionError.malformed }
        return numeric.doubleValue
    }

    package static func flag(_ value: Any?) throws -> Bool {
        guard let numeric = value as? NSNumber, CFGetTypeID(numeric) == CFBooleanGetTypeID() else {
            throw ContentProtectionError.malformed
        }
        return numeric.boolValue
    }

    /// Fixed lengths keep ciphertext size from giving away battery digits, charging or status choices.
    static func padded(_ fields: Row, bytes: Int) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= bytes else { throw ContentProtectionError.malformed }
        data.append(Data(repeating: 32, count: bytes - data.count))
        return data
    }

    package static func open(
        _ raw: Any?, binding: ContentBinding, author: UUID, bytes: Int, encryption: PaeoniaEncryption
    ) throws -> Row {
        guard let wire = raw as? String, wire.utf8.count < 2_048 else { throw ContentProtectionError.malformed }
        let content = try encryption.open(wire, for: binding, author: author)
        guard content.count == bytes else { throw ContentProtectionError.malformed }
        return try row(JSONSerialization.jsonObject(with: content))
    }

    struct Point {
        let latitude: Double
        let longitude: Double
        let accuracy: Double?

        init(_ values: Row, prefix: String = "") throws {
            latitude = try number(values[prefix + "latitude"], in: -90...90)
            longitude = try number(values[prefix + "longitude"], in: -180...180)
            let raw = values[prefix + "accuracy_m"]
            accuracy = absent(raw) ? nil : try number(raw, in: 0...100_000)
        }

        var fields: Row {
            ["latitude": latitude, "longitude": longitude, "accuracy_m": accuracy as Any? ?? NSNull()]
        }
    }

    struct Fix {
        let point: Point
        let capturedAt: Int64
        let operation: UUID
        let wire: String

        init(_ fields: Row, author: UUID?, encryption: PaeoniaEncryption) throws {
            guard let author, try id(fields["user_id"]) == author,
                  try id(fields["couple_id"]) == encryption.requireIdentity().coupleID,
                  let sealed = fields["sealed_fix"] as? String else { throw ContentProtectionError.wrongContext }
            wire = sealed
            operation = try id(fields["client_operation_id"])
            capturedAt = try milliseconds(fields["captured_at"])
            let binding = fixBinding(author, operation, capturedAt)
            point = try Point(open(wire, binding: binding, author: author, bytes: 192, encryption: encryption))
        }
    }

    private static func fixBinding(_ owner: UUID, _ operation: UUID, _ time: Int64) -> ContentBinding {
        ContentBinding("location_fix", object: owner.encryptionID, revision: "\(operation.encryptionID):\(time)")
    }

    private static func protectFix(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let me = try expectedIdentity(&args, encryption)
        guard try id(args["p_couple_id"]) == me.coupleID else { throw ContentProtectionError.wrongContext }
        let operation = try id(args["p_client_operation_id"])
        let binding = try fixBinding(me.userID, operation, milliseconds(args["p_captured_at"]))
        let position = try Point(args, prefix: "p_")
        let sealed = try encryption.seal(padded(position.fields, bytes: 192), for: binding)
        for name in ["p_latitude", "p_longitude", "p_accuracy_m"] { args.removeValue(forKey: name) }
        args["p_sealed_fix"] = sealed
        guard try me == encryption.requireIdentity() else { throw ContentProtectionError.revoked }
    }

    private static func visible(_ input: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let prefix = "partner_location_"
        guard ["latitude", "longitude", "accuracy_m"].allSatisfy({ absent(input[prefix + $0]) }) else {
            throw ContentProtectionError.malformed
        }
        guard input["visibility_state"] as? String == "visible" else {
            guard absent(input["partner_location_fix"]), absent(input["partner_location_captured_at"]) else {
                throw ContentProtectionError.wrongContext
            }
            return input
        }
        let me = try encryption.requireIdentity()
        guard try id(input["viewer_user_id"]) == me.userID, try id(input["couple_id"]) == me.coupleID,
              try id(input["partner_user_id"]) == me.partnerID, try flag(input["viewer_sharing_enabled"]),
              try flag(input["partner_sharing_enabled"]), absent(input["viewer_paused_until"]) else {
            throw ContentProtectionError.wrongContext
        }
        var result = input
        let position = try row(result.removeValue(forKey: "partner_location_fix"))
        let fix = try Fix(position, author: me.partnerID, encryption: encryption)
        guard try milliseconds(input["partner_location_captured_at"]) == fix.capturedAt else {
            throw ContentProtectionError.wrongContext
        }
        for (key, value) in fix.point.fields { result[prefix + key] = value }
        return result
    }

    private static func weatherPosition(_ input: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let me = try encryption.requireIdentity()
        let fix = try Fix(input, author: me.partnerID, encryption: encryption)
        // Only the rounded position leaves this verifier on the WeatherKit path.
        return [
            "client_operation_id": fix.operation.encryptionID,
            "latitude": (fix.point.latitude * 100).rounded() / 100,
            "longitude": (fix.point.longitude * 100).rounded() / 100
        ]
    }
}
