import Foundation

/// HTTP and live subscriptions pass through the same field-specific verifier
/// before a feature decodes, caches or displays a row.
package nonisolated enum ContentWire {
    /// A cached approval only unlocks local reads. The directory must be
    /// checked again before starting a new feed, send, download or call.
    package static func availableDuringOfflineRead(_ path: String) -> Bool {
        switch path {
        case "encryption:directory_state", "encryptionHistory:read_page",
             "identity:launch", "identity:ensure_current_user", "access:get_access_snapshot",
             "accountDeletion:request_account_deletion":
            true
        case "location:update_location_sharing_preference", "memberStatus:set_shares_battery",
             "location:report_location_device_state":
            // Opt-ins still require an online signature in LocationProtection.
            true
        default:
            false
        }
    }

    // A response can combine several features. Run all matching readers in
    // order, including the separate media step after the daily answer.
    private static let routes: [any ContentRoute.Type] = [
        StoryProtection.self, ChatProtection.self, MemoryProtection.self, DailyProtection.self,
        WidgetMediaProtection.self, LocationProtection.self, CreationGameProtection.self,
        WordGameProtection.self, SecretGameProtection.self, BoardProtection.self,
        ProfileProtection.self, DrawGuessProtection.self
    ]

    package static func handles(_ path: String) -> Bool {
        PaeoniaEncryption.readerRoutes.contains(path) || routes.contains { $0.handles(path) }
    }

    package static func request(_ body: Data, path: String, encryption: PaeoniaEncryption) throws -> Data {
        guard handles(path) else { return body }
        guard var envelope = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              var arguments = envelope["args"] as? [String: Any] else {
            throw ContentProtectionError.malformed
        }
        for route in routes where route.handles(path) {
            try route.protect(path: path, arguments: &arguments, encryption: encryption)
        }
        arguments["p_reader"] = try encryption.readerProof(for: path)
        envelope["args"] = arguments
        return try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    package static func response(_ body: Data, path: String, encryption: PaeoniaEncryption) throws -> Data {
        guard handles(path) else { return body }
        guard var envelope = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw ContentProtectionError.malformed
        }
        guard envelope["status"] as? String == "success", var value = envelope["value"] else { return body }
        try reveal(path: path, value: &value, encryption: encryption)
        envelope["value"] = value
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    package static func live(_ data: Data, path: String, encryption: PaeoniaEncryption) throws -> Data {
        guard handles(path) else { return data }
        var value = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try reveal(path: path, value: &value, encryption: encryption)
        return try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
    }

    private static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        guard !(value is NSNull) else { return }
        for route in routes where route.handles(path) {
            try route.reveal(path: path, value: &value, encryption: encryption)
        }
        if path == "gameConversations:get_game_conversation" {
            try revealGame(&value, encryption: encryption)
        }
    }

    private static func revealGame(_ value: inout Any, encryption: PaeoniaEncryption) throws {
        guard var row = value as? [String: Any], let kind = row["kind"] as? String, var result = row["result"] else {
            throw ContentProtectionError.malformed
        }
        switch kind {
        case "connect_four", "dots_and_boxes", "ultimate_tic_tac_toe", "ludo":
            try BoardProtection.revealHistoryGame(&result, encryption: encryption)
        case "draw_and_guess":
            guard let round = result as? [String: Any],
                  let guesses = row["guesses"] as? [String], guesses.isEmpty else {
                throw ContentProtectionError.wrongContext
            }
            guard let opened = try DrawGuessProtection.revealHistoryRound(round, encryption: encryption) else {
                value = NSNull()
                return
            }
            result = opened
            row["guesses"] = opened["guesses"]
        case "story_chain", "exquisite_corpse":
            let route: CreationGameProtection.Route = kind == "story_chain" ? .story : .figure
            try CreationGameProtection.reveal(path: route.rawValue, value: &result, encryption: encryption)
        case "mind_meld", "consensio", "piccante", "guess_my_spot":
            // Their readers already handle the conversation envelope above.
            break
        default:
            throw ContentProtectionError.wrongContext
        }
        row["result"] = result
        value = result is NSNull ? NSNull() : row
    }
}

private nonisolated protocol ContentRoute: SendableMetatype {
    static func handles(_ path: String) -> Bool
    static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws
    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws
}

extension StoryProtection: ContentRoute {}
extension ChatProtection: ContentRoute {}
extension MemoryProtection: ContentRoute {}
extension DailyProtection: ContentRoute {}
extension LocationProtection: ContentRoute {}
extension CreationGameProtection: ContentRoute {}
extension WordGameProtection: ContentRoute {}
extension SecretGameProtection: ContentRoute {}
extension BoardProtection: ContentRoute {}
extension ProfileProtection: ContentRoute {}
extension DrawGuessProtection: ContentRoute {}

nonisolated extension WidgetMediaProtection: ContentRoute {
    // These routes only read widget projections. The media uploader seals
    // drawings, photos and descriptions before each respective write.
    package static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) {}
}
