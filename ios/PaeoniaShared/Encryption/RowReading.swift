import Foundation

/// Reads the untyped rows of a server response. A missing or mistyped value throws `.malformed`.
package nonisolated protocol RowReading {}

package nonisolated extension RowReading {
    static func row(_ value: Any?) throws -> [String: Any] {
        guard let row = value as? [String: Any] else { throw ContentProtectionError.malformed }
        return row
    }

    static func rows(_ value: Any?) throws -> [[String: Any]] {
        guard let rows = value as? [[String: Any]] else { throw ContentProtectionError.malformed }
        return rows
    }

    static func string(_ row: [String: Any], _ key: String) throws -> String {
        guard let string = row[key] as? String else { throw ContentProtectionError.malformed }
        return string
    }

    static func id(_ value: Any?) throws -> UUID {
        guard let string = value as? String, let id = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return id
    }

    static func id(_ row: [String: Any], _ key: String) throws -> UUID {
        try id(row[key])
    }

    static func absent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    static func present(_ row: [String: Any], _ key: String) -> Bool {
        !absent(row[key])
    }
}
