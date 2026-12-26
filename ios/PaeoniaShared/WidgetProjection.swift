import CryptoKit
import Foundation

/// Authenticated local files for WidgetKit. The App Group contains neither the
/// key nor plaintext fallbacks. A missing, locked or purged key means no preview.
nonisolated enum WidgetProjection {
    static func read(_ url: URL, in container: URL) throws -> Data {
        #if WIDGET_EXTENSION
        let enabled = UserDefaults(suiteName: "group.no.paeonia.app")?.bool(forKey: "paeonia.appLock.enabled")
        guard enabled == false else { throw CocoaError(.fileReadNoPermission) }
        #endif
        let context = try context(for: url, in: container, writing: false)
        let data = try Data(contentsOf: url)
        let key = try WidgetProjectionKeychain.previews(in: container).read()
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: context)
    }

    static func write(_ bytes: Data, to url: URL, in container: URL) throws {
        let context = try context(for: url, in: container, writing: true)
        let key = try WidgetProjectionKeychain.previews(in: container).forWriting()
        guard let sealed = try AES.GCM.seal(bytes, using: key, authenticating: context).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        var directory = url.deletingLastPathComponent()
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try directory.setResourceValues(resource)
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
    }

    /// Use the validated path the reader requested as the associated data.
    /// Moving one file over another must never display a different drawing.
    private static func context(for url: URL, in container: URL, writing: Bool) throws -> Data {
        let root = container.pathComponents
        let parts = url.pathComponents
        guard url.isFileURL, container.isFileURL, parts.starts(with: root) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let suffix = parts.dropFirst(root.count)
        let relative = suffix.joined(separator: "/")
        guard relative == "Widget/current.json"
            || relative == WidgetProjectionApproval.path || relative == "Widget/private-details"
            || relative == "Widget/dates"
            || relative == "Widget/partner-weather"
            || relative == "Widget/lock-screen.json"
            || relative == "Notifications/partner-avatar"
            || relative.wholeMatch(of: /Widget\/previews\/[a-zA-Z0-9._-]+\.png/) != nil
        else { throw CocoaError(.fileReadNoPermission) }
        // On iOS a missing destination can keep the /var alias even when
        // the container resolves to /private/var. Check each entry beneath
        // the trusted container directly, including a dangling final link.
        var item = container
        for component in suffix.dropLast() {
            item.append(path: component)
            try require(.typeDirectory, at: item)
        }
        do {
            try require(.typeRegular, at: url)
        } catch CocoaError.fileReadNoSuchFile where writing {
            // A first publication has no file yet.
        }
        return Data("paeonia.widget.v1/\(relative)".utf8)
    }

    private static func require(_ type: FileAttributeType, at url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == type else { throw CocoaError(.fileReadNoPermission) }
    }
}
