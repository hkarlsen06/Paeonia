import Foundation

/// A JSON tree that ConvexMobile can decode any query result into.
///
/// ConvexMobile decodes with a plain `JSONDecoder` and offers no way to change
/// it. That decoder cannot read the ISO-8601 date strings our DTOs use, and it
/// can reject whole-number doubles for `Int` fields. The transport therefore
/// subscribes with this type, calls `normalizedData()`, and the service decodes
/// that text with `PaeoniaConvexClient.decoder`.
nonisolated enum LiveJSON: Decodable, Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([LiveJSON])
    case object([String: LiveJSON])

    init(from decoder: any Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: AnyKey.self) {
            if let tagged = Self.taggedNumber(in: keyed) {
                self = tagged
                return
            }
            var object: [String: LiveJSON] = [:]
            for key in keyed.allKeys {
                object[key.stringValue] = try keyed.decode(LiveJSON.self, forKey: key)
            }
            self = .object(object)
            return
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            var items: [LiveJSON] = []
            while !unkeyed.isAtEnd {
                items.append(try unkeyed.decode(LiveJSON.self))
            }
            self = .array(items)
            return
        }

        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let value = try? single.decode(String.self) {
            self = .string(value)
        } else if let value = try? single.decode(Bool.self) {
            self = .bool(value)
        } else {
            self = .number(try single.decode(Double.self))
        }
    }

    /// JSON text where every whole number is written without a fraction
    /// (`5`, not `5.0`), so `Int` DTO fields always decode. Serializes directly to UTF-8 bytes
    /// without Foundation dictionary/array bridging or `JSONSerialization`.
    func normalizedData() throws -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(256)
        try writeJSON(into: &bytes)
        return Data(bytes)
    }

    private func writeJSON(into bytes: inout [UInt8]) throws {
        switch self {
        case .null:
            bytes.append(contentsOf: [110, 117, 108, 108]) // "null"
        case let .bool(value):
            if value {
                bytes.append(contentsOf: [116, 114, 117, 101]) // "true"
            } else {
                bytes.append(contentsOf: [102, 97, 108, 115, 101]) // "false"
            }
        case let .integer(value):
            bytes.append(contentsOf: String(value).utf8)
        case let .number(value):
            guard value.isFinite else {
                throw EncodingError.invalidValue(
                    value,
                    EncodingError.Context(codingPath: [], debugDescription: "Non-finite number in LiveJSON")
                )
            }
            // 2^53 is the largest range where every integer is exact in a Double.
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
                bytes.append(contentsOf: String(Int64(value)).utf8)
            } else {
                bytes.append(contentsOf: String(value).utf8)
            }
        case let .string(value):
            Self.writeEscapedString(value, into: &bytes)
        case let .array(items):
            bytes.append(91) // '['
            for (index, item) in items.enumerated() {
                if index > 0 { bytes.append(44) } // ','
                try item.writeJSON(into: &bytes)
            }
            bytes.append(93) // ']'
        case let .object(object):
            bytes.append(123) // '{'
            var first = true
            for (key, value) in object {
                if !first { bytes.append(44) } // ','
                first = false
                Self.writeEscapedString(key, into: &bytes)
                bytes.append(58) // ':'
                try value.writeJSON(into: &bytes)
            }
            bytes.append(125) // '}'
        }
    }

    private static func writeEscapedString(_ string: String, into bytes: inout [UInt8]) {
        bytes.append(34) // '"'
        for byte in string.utf8 {
            switch byte {
            case 34: bytes.append(contentsOf: [92, 34]) // \"
            case 92: bytes.append(contentsOf: [92, 92]) // \\
            case 8: bytes.append(contentsOf: [92, 98]) // \b
            case 12: bytes.append(contentsOf: [92, 102]) // \f
            case 10: bytes.append(contentsOf: [92, 110]) // \n
            case 13: bytes.append(contentsOf: [92, 114]) // \r
            case 9: bytes.append(contentsOf: [92, 116]) // \t
            case 0..<32:
                let hex: [UInt8] = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 97, 98, 99, 100, 101, 102]
                bytes.append(contentsOf: [92, 117, 48, 48, hex[Int(byte >> 4)], hex[Int(byte & 0xF)]])
            default:
                bytes.append(byte)
            }
        }
        bytes.append(34) // '"'
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    /// Convex wraps int64 and special doubles in single-key tagged objects.
    private static func taggedNumber(in keyed: KeyedDecodingContainer<AnyKey>) -> LiveJSON? {
        guard keyed.allKeys.count == 1, let key = keyed.allKeys.first else {
            return nil
        }
        switch key.stringValue {
        case "$integer":
            guard let encoded = try? keyed.decode(String.self, forKey: key) else { return nil }
            return int64(from: encoded).map { .integer($0) }
        case "$float":
            guard let encoded = try? keyed.decode(String.self, forKey: key) else { return nil }
            return double(from: encoded).map { .number($0) }
        default:
            return nil
        }
    }

    private static func int64(from base64: String) -> Int64? {
        guard let data = Data(base64Encoded: base64), data.count == 8 else {
            return nil
        }
        return data.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(as: Int64.self)) }
    }

    private static func double(from base64: String) -> Double? {
        guard let data = Data(base64Encoded: base64), data.count == 8 else {
            return nil
        }
        return data.withUnsafeBytes { Double(bitPattern: UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))) }
    }
}
