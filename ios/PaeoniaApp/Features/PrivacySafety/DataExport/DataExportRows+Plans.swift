import Foundation

nonisolated extension DataExportRows {
    func readPlans(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "memories", "visits":
            try readPlace(table, row: &row, missing: missing)
        case "countdowns", "call_plans", "together_list_items":
            try readTitle(table, row: &row, missing: missing)
        case "memory_notes":
            try own(row, "user_id")
            if row["body"] != nil {
                let field = try Field("memory_note", id(row, "memory_id"), id(row, "body_revision"))
                try text("body", field, row: &row, missing: missing)
            }
            row["body_revision"] = nil
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readTitle(_ table: String, row: inout Row, missing: Missing) throws {
        if table == "call_plans" { try own(row, "created_by_user_id") }
        defer { row["title_revision"] = nil }
        guard let title = row["title"] as? String else { return }
        let item = try id(row, "id")
        let field: Field
        switch table {
        case "call_plans":
            try author(of: title, is: id(row, "saved_by_user_id"))
            field = try Field("call_plan_title", item, id(row, "title_revision"), shared: true)
        case "together_list_items":
            try author(of: title, is: id(row, "added_by_user_id"))
            field = Field("together_item", item, item, shared: true)
        default:
            field = try Field("countdown_title", item, id(row, "title_revision"), shared: true)
        }
        try text("title", field, row: &row, missing: missing)
    }

    private func readPlace(_ table: String, row: inout Row, missing: Missing) throws {
        guard row["place"] == nil else { throw DataExportServiceError.integrity }
        if table == "memories", row["title"] != nil {
            let item = try id(row, row["title_object"] == nil ? "id" : "title_object")
            let revision = try id(row, "title_revision")
            let memory = try id(row, "id")
            guard item == memory || revision == memory else { throw DataExportServiceError.integrity }
            let field = Field("memory_title", item, revision, shared: true)
            try text("title", field, row: &row, missing: missing)
        }
        row["title_object"] = nil
        row["title_revision"] = nil
        if let wire = row.removeValue(forKey: "sealed_place") {
            let kind = table == "memories" ? "memory_place" : "visit_place"
            let field = try Field(kind, id(row, "id"), id(row, "place_revision"), shared: true)
            if let place = try object(wire, field: field, row: row, as: "place", missing: missing) {
                row["place"] = place
            }
        }
        row["place_revision"] = nil
    }

    func author(of wire: String, is expected: String) throws {
        guard try encryption.inspect(wire).author.encryptionID == expected else {
            throw DataExportServiceError.integrity
        }
    }

    func object(_ wire: Any?, field: Field, row: Row, as name: String, missing: Missing) throws -> Row? {
        guard let data = try open(wire, field: field, row: row, as: name, missing: missing) else { return nil }
        guard let object = try JSONSerialization.jsonObject(with: data) as? Row else {
            throw DataExportServiceError.integrity
        }
        return object
    }
}
