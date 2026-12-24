import Foundation

extension Sequence where Element == UInt8 {
    /// Lowercase hex digits for each byte. Works on `Data` and on CryptoKit digests.
    package nonisolated var paeoniaHexString: String {
        let digits = Array("0123456789abcdef")
        var hex = ""
        hex.reserveCapacity(underestimatedCount * 2)
        for byte in self {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 15)])
        }
        return hex
    }
}
