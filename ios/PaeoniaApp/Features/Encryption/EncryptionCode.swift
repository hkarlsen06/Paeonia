import Foundation

/// The 32-character codes two phones compare, as a person types and reads them.
/// `VerificationCode.check` stays the only real check. This only shapes what is typed.
nonisolated enum EncryptionCode {
    static let length = 32
    private static let groupLength = 4

    /// Preserve an extra character so a pasted longer code can never be
    /// approved by truncation. O, I and L stand for the digits they resemble.
    static func normalized(_ input: String) -> String {
        var result = ""
        for character in input where !character.isWhitespace && character != "-" {
            switch character {
            case "O", "o": result.append("0")
            case "I", "i", "L", "l": result.append("1")
            case "a"..."f": result.append(contentsOf: character.uppercased())
            default: result.append(character)
            }
            if result.count > length { break }
        }
        return result
    }

    static func isInvalid(_ input: String) -> Bool {
        let code = normalized(input)
        return code.count > length || !code.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// Groups of four, as the other phone shows them.
    static func grouped(_ input: String) -> String {
        groups(input).joined(separator: " ")
    }

    static func groups(_ input: String) -> [String] {
        let characters = Array(normalized(input))
        return stride(from: 0, to: characters.count, by: groupLength).map {
            String(characters[$0..<min($0 + groupLength, characters.count)])
        }
    }

    static func isComplete(_ input: String) -> Bool {
        !isInvalid(input) && normalized(input).count == length
    }

    /// True when someone typed the code this phone shows instead of the other phone's.
    static func isSame(_ input: String, as shown: String) -> Bool {
        isComplete(input) && normalized(input) == normalized(shown)
    }
}
