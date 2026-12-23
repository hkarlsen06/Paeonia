import Foundation

// Countdowns, visits, the together list and call plans. Their dates and times stay readable for the
// server's reminders. Titles and places do not.
nonisolated extension MemoryProtection {
    static let planPaths: Set<String> = [
        "countdowns:save_countdown", "countdowns:get_countdowns",
        "visits:save_visit", "visits:get_visits", "visits:dismiss_visit_memory_prompt",
        "visits:save_together_item", "visits:set_together_item_done",
        "callPlans:save_call_plan", "callPlans:skip_call_plan", "callPlans:get_call_plans",
    ]

    static func protectPlan(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws {
        switch path {
        case "countdowns:save_countdown":
            try TextField.countdownTitle.seal(
                &arguments, "p_title", object: id(arguments, "p_countdown_id"),
                revision: id(arguments, "p_client_operation_id"), encryption
            )
        case "visits:save_visit":
            try sealPlace(
                &arguments, "visit_place", object: id(arguments, "p_visit_id"),
                revision: id(arguments, "p_client_operation_id"), encryption
            )
        case "visits:save_together_item", "visits:set_together_item_done":
            // A title never changes, so the add and every tick seal it for the item id. Each operation
            // keeps its own retry bytes, so an earlier one cannot block a tick after a key rotation.
            let item = try id(arguments, "p_item_id")
            try TextField.togetherItem.seal(
                &arguments, "p_title", object: item, revision: item,
                operation: id(arguments, "p_client_operation_id"), encryption
            )
        case "callPlans:save_call_plan":
            // A plan save has no client operation, so each save names its own revision.
            guard let title = arguments["p_title"], !(title is NSNull),
                  let text = title as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                arguments["p_title"] = NSNull()
                arguments["p_title_revision"] = nil
                return
            }
            let revision = UUID()
            try TextField.callPlanTitle.seal(
                &arguments, "p_title", object: id(arguments, "p_plan_id"), revision: revision, encryption
            )
            arguments["p_title_revision"] = revision.encryptionID
        case "countdowns:get_countdowns", "visits:get_visits", "visits:dismiss_visit_memory_prompt",
             "callPlans:skip_call_plan", "callPlans:get_call_plans":
            return
        default: throw ContentProtectionError.wrongContext
        }
    }

    static func revealPlan(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "countdowns:get_countdowns":
            guard var page = value as? Row, let rows = page["countdowns"] as? [Row] else {
                throw ContentProtectionError.malformed
            }
            try requireCouple(page, encryption)
            page["countdowns"] = try rows.map { try historyRow($0, encryption, .title, open: countdown) }
            value = page
        case "visits:get_visits":
            guard var page = value as? Row, let visits = page["visits"] as? [Row],
                  let items = page["items"] as? [Row] else { throw ContentProtectionError.malformed }
            try requireCouple(page, encryption)
            page["visits"] = try visits.map { try historyRow($0, encryption, .place, open: visit) }
            page["items"] = try items.map { try historyRow($0, encryption, .title, open: item) }
            value = page
        case "callPlans:get_call_plans":
            guard var page = value as? Row, let plans = page["plans"] as? [Row] else {
                throw ContentProtectionError.malformed
            }
            page["plans"] = try plans.map { try historyRow($0, encryption, .title, open: plan) }
            value = page
        default:
            try revealAcknowledgement(path: path, value: &value, encryption: encryption)
        }
    }

    private static func revealAcknowledgement(
        path: String, value: inout Any, encryption: PaeoniaEncryption
    ) throws {
        if value is NSNull { return }
        guard let row = value as? Row, row["unreadable"] == nil else { throw ContentProtectionError.malformed }
        switch path {
        case "countdowns:save_countdown":
            value = try countdown(row, encryption)
        case "visits:save_visit":
            value = try visit(row, encryption)
        case "visits:dismiss_visit_memory_prompt":
            // It sends no place, so one this phone can't open must not hold it up.
            value = try historyRow(row, encryption, .place, open: visit)
        case "visits:save_together_item", "visits:set_together_item_done":
            value = try item(row, encryption)
        case "callPlans:save_call_plan", "callPlans:skip_call_plan":
            value = try plan(row, encryption)
        default: throw ContentProtectionError.wrongContext
        }
    }

    /// Each of these rows has just one private field. Only reads may miss a key.
    private static func historyRow(
        _ row: Row, _ encryption: PaeoniaEncryption, _ unavailable: Unavailable,
        open: (Row, PaeoniaEncryption) throws -> Row
    ) throws -> Row {
        var read = try HistoryRead(row)
        var output = row
        try read.verify { output = try open(row, encryption) }
        if read.unavailable { unavailable.redact(&output) }
        return output
    }

    private static func countdown(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var output = row
        output["title"] = try TextField.countdownTitle.open(
            row["title"], object: id(row, "id"), revision: id(row, "title_revision"),
            authors: members(encryption), encryption
        )
        output["title_revision"] = nil
        return output
    }

    private static func visit(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var output = row
        try openPlace(&output, "visit_place", object: id(row, "id"), encryption)
        return output
    }

    private static func item(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let itemID = try id(row, "id")
        let author = try id(row, "added_by_user_id")
        guard try members(encryption).contains(author) else { throw ContentProtectionError.wrongContext }
        var output = row
        output["title"] = try TextField.togetherItem.open(
            row["title"], object: itemID, revision: itemID,
            authors: [author], encryption
        )
        return output
    }

    private static func plan(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var output = row
        output["title_revision"] = nil
        guard let title = row["title"], !(title is NSNull) else {
            guard row["title_revision"] == nil || row["title_revision"] is NSNull else {
                throw ContentProtectionError.malformed
            }
            return output
        }
        guard let savedByMe = row["saved_by_me"] as? Bool else { throw ContentProtectionError.malformed }
        let identity = try encryption.requireIdentity()
        guard let saver = savedByMe ? identity.userID : identity.partnerID else {
            throw ContentProtectionError.unverified
        }
        output["title"] = try TextField.callPlanTitle.open(
            title, object: id(row, "plan_id"), revision: id(row, "title_revision"),
            authors: [saver], encryption
        )
        return output
    }
}
