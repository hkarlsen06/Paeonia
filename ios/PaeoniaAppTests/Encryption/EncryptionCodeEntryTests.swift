import Foundation
import Testing
@testable import PaeoniaApp

/// A code typed as a person reads it off the other phone reaches the real check intact.
struct EncryptionCodeEntryTests {
    private let shown = VerificationCode.display("synthetic transcript")

    @Test func codeTypedAsReadPassesTheCheck() throws {
        let typed = shown.lowercased().replacingOccurrences(of: " ", with: "-")
        let entered = EncryptionCode.normalized(typed)
        #expect(EncryptionCode.isComplete(entered))
        try VerificationCode.check(entered, expected: shown)
        try VerificationCode.check(EncryptionCode.normalized(EncryptionCode.grouped(entered)), expected: shown)
    }

    @Test func lookalikeLettersCountAsDigits() throws {
        let typed = shown.replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "l")
        try VerificationCode.check(EncryptionCode.normalized(typed), expected: shown)
    }

    @Test func extraOrMissingCharactersNeverPass() {
        let entered = EncryptionCode.normalized(shown + "AB")
        #expect(!EncryptionCode.isComplete(entered))
        #expect(!EncryptionCode.isComplete(EncryptionCode.normalized(shown + "!")))
        #expect(!EncryptionCode.isComplete(EncryptionCode.normalized(String(shown.dropLast()) + "Z")))
        #expect(throws: (any Error).self) { try VerificationCode.check(entered, expected: shown) }
        #expect(!EncryptionCode.isComplete(String(shown.dropLast())))
        #expect(throws: (any Error).self) {
            try VerificationCode.check(EncryptionCode.normalized(String(shown.dropLast())), expected: shown)
        }
        #expect(throws: (any Error).self) {
            try VerificationCode.check(EncryptionCode.normalized(VerificationCode.display("other")), expected: shown)
        }
    }

    @Test func ownCodeIsRecognisedOnlyWhenComplete() {
        #expect(EncryptionCode.isSame(shown.lowercased(), as: shown))
        #expect(!EncryptionCode.isSame(String(shown.prefix(8)), as: shown))
        #expect(!EncryptionCode.isSame(VerificationCode.display("other"), as: shown))
    }
}
