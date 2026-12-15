import Foundation

nonisolated extension DataExportRows {
    func readAccount(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "users":
            try own(row, "id")
        case "profiles":
            try readProfile(row: &row, missing: missing)
        case "couple_members":
            try own(row, "user_id")
            if row["partner_nickname"] != nil {
                let field = try Field(
                    "partner_nickname", id(row, "couple_id"), id(row, "nickname_revision"), audience: .personal
                )
                try text("partner_nickname", field, row: &row, missing: missing)
            }
            row["nickname_revision"] = nil
        case "latest_partner_locations":
            try readLocation(row: &row, missing: missing)
        case "member_status":
            try readStatus(row: &row, missing: missing)
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readProfile(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        guard row["shared_display_name"] == nil, row["talk_status"] == nil else {
            throw DataExportServiceError.integrity
        }
        if row["display_name"] != nil {
            let field = try Field("profile_name", id(row, "user_id"), id(row, "name_revision"), audience: .personal)
            try text("display_name", field, row: &row, missing: missing)
        }
        row["name_revision"] = nil
    }

    private func readLocation(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        let columns = ["latitude", "longitude", "accuracy_m"]
        guard columns.allSatisfy({ row[$0] == nil }) else { throw DataExportServiceError.integrity }
        guard let wire = row.removeValue(forKey: "sealed_fix") else { return }
        let revision = try id(row, "client_operation_id") + ":" + milliseconds(row["captured_at"])
        let field = try Field("location_fix", id(row, "user_id"), revision)
        guard let values = try object(wire, field: field, row: row, as: "location", missing: missing) else { return }
        for key in columns { row[key] = values[key] }
    }

    private func readStatus(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        guard row["battery"] == nil, row["weather"] == nil, row["talk_status"] == nil else {
            throw DataExportServiceError.integrity
        }
        let user = try id(row, "user_id")
        if var battery = row.removeValue(forKey: "sealed_battery") as? Row {
            guard let device = battery["device"] as? String, battery["level"] == nil, battery["charging"] == nil else {
                throw DataExportServiceError.integrity
            }
            let revision = try milliseconds(battery["reported_at"]) + ":" + device
            let field = Field("member_battery", user, revision)
            let wire = battery.removeValue(forKey: "value")
            if let values = try object(wire, field: field, row: row, as: "battery", missing: missing) {
                battery["level"] = values["level"]
                battery["charging"] = values["charging"]
            }
            row["battery"] = battery
        }
        if var talk = row.removeValue(forKey: "sealed_talk") as? Row {
            guard talk["busy"] == nil, talk["busy_until"] == nil, talk["source"] == nil else {
                throw DataExportServiceError.integrity
            }
            let revision = try milliseconds(talk["set_at"]) + ":" + milliseconds(talk["quiet_through"])
            let field = Field("member_talk", user, revision)
            talk["quiet_through"] = nil
            let wire = talk.removeValue(forKey: "value")
            if let values = try object(wire, field: field, row: row, as: "talk_status", missing: missing) {
                for key in ["busy", "busy_until", "source"] { talk[key] = values[key] }
            }
            row["talk_status"] = talk
        }
    }

    private func milliseconds(_ value: Any?) throws -> String {
        guard let string = value as? String,
              let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) else {
            throw DataExportServiceError.integrity
        }
        return String(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
    }
}
