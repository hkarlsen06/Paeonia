import CryptoKit
import Foundation

/// Piccante and Guess my spot keep hidden choices, places and guesses sealed on the wire, and
/// hand the game screens the same rows a legacy server sent.
nonisolated enum SecretGameProtection {
    typealias Row = [String: Any]

    static let conversation = "gameConversations:get_game_conversation"

    static func handles(_ path: String) -> Bool {
        piccantePaths.contains(path) || guessMySpotPaths.contains(path) || path == conversation
    }

    static func protect(path: String, arguments: inout Row, encryption: PaeoniaEncryption) throws {
        switch path {
        case "piccante:hide_piccante_chili": try protectHide(&arguments, encryption)
        case "guessMySpot:send_guess_my_spot_photo": try protectSpot(&arguments, encryption)
        case "guessMySpot:submit_guess_my_spot_guess": try protectGuess(&arguments, encryption)
        default: break
        }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        if path == conversation {
            var result = try row(value)
            switch result["kind"] as? String {
            case "piccante": result["result"] = try piccanteGame(row(result["result"]), encryption, historical: true)
            case "guess_my_spot": result["result"] = try round(row(result["result"]), encryption)
            default: return
            }
            value = result
        } else if piccantePaths.contains(path) {
            value = path == "piccante:get_piccante_result"
                ? try piccanteGame(value, encryption, historical: true) : try piccanteState(value, encryption)
        } else if guessMySpotPaths.contains(path) {
            value = try guessMySpot(path: path, value, encryption)
        }
    }

    // MARK: - Shared readers

    static func row(_ raw: Any?) throws -> Row {
        guard let value = raw as? Row else { throw ContentProtectionError.malformed }
        return value
    }

    static func id(_ value: Any?) throws -> UUID {
        guard let text = value as? String, let result = UUID(uuidString: text) else {
            throw ContentProtectionError.malformed
        }
        return result
    }

    static func absent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    static func integer(_ value: Any?, in range: ClosedRange<Int>) throws -> Int {
        guard let numeric = value as? NSNumber, CFGetTypeID(numeric) != CFBooleanGetTypeID(),
              let whole = Int(exactly: numeric.doubleValue), range.contains(whole) else {
            throw ContentProtectionError.malformed
        }
        return whole
    }

    /// The pair this phone verified. Every author on a game row must be one of the two.
    static func members(_ encryption: PaeoniaEncryption) throws -> (me: UUID, partner: UUID) {
        let identity = try encryption.requireIdentity()
        guard identity.coupleID != nil, let partner = identity.partnerID else {
            throw ContentProtectionError.unverified
        }
        return (identity.userID, partner)
    }

    static func padded(_ data: Data, bytes: Int) throws -> Data {
        guard data.count <= bytes else { throw ContentProtectionError.malformed }
        return data + Data(repeating: 32, count: bytes - data.count)
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
