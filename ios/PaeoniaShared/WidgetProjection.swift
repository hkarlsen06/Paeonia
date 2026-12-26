import CryptoKit
import Darwin
import Foundation

/// Authenticated local files for WidgetKit. The App Group contains neither the
/// key nor plaintext fallbacks. A missing, locked or purged key means no preview.
///
/// WidgetKit draws a widget again whenever it likes, also while the phone is locked, and a widget
/// that can't open its files then has nothing to show. So the files the widgets draw, and their key,
/// open from the first unlock after a restart. With App lock on the widgets show none of it, and the
/// files and the key open only while the phone is unlocked.
nonisolated enum WidgetProjection {
    /// The files a widget opens, besides the drawing's previews. The app alone opens the others.
    private static let widgetPaths: Set = [
        "Widget/current.json", WidgetProjectionApproval.path, WidgetPrivateDetails.path, WidgetSavedDates.path,
        LockScreenCache.relativePath,
    ]
    private static let previews = "Widget/previews"

    /// The settings the app shares with its widgets, once they say who is signed in. Before the first
    /// unlock after a restart iOS reads them as empty, which would also say that App lock is off.
    private static var settings: UserDefaults? {
        let settings = UserDefaults(suiteName: "group.no.paeonia.app")
        return settings?.string(forKey: WidgetProjectionApproval.ownerKey) == nil ? nil : settings
    }

    /// The app's own setting (`UserDefaultsAppLockStore`). On when it can't be read.
    static var isAppLockOn: Bool { settings?.bool(forKey: "paeonia.appLock.enabled") ?? true }

    static func read(_ url: URL, in container: URL) throws -> Data {
        #if WIDGET_EXTENSION
        guard !isAppLockOn else { throw CocoaError(.fileReadNoPermission) }
        #endif
        let context = context(for: try relativePath(of: url, in: container, writing: false))
        let data = try Data(contentsOf: url)
        let key = try WidgetProjectionKeychain.previews(in: container).read()
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: context)
    }

    static func write(_ bytes: Data, to url: URL, in container: URL) throws {
        let path = try relativePath(of: url, in: container, writing: true)
        let keychain = WidgetProjectionKeychain.previews(in: container)
        let key = try keychain.forWriting()
        guard let sealed = try AES.GCM.seal(bytes, using: key, authenticating: context(for: path)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        var directory = url.deletingLastPathComponent()
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try directory.setResourceValues(resource)
        let isForWidgets = widgetPaths.contains(path) || path.hasPrefix("\(previews)/")
        try sealed.write(to: url, options: [
            .atomic, isForWidgets ? writingOption(in: container) : .completeFileProtection,
        ])
    }

    /// How a file the widgets draw from is saved now. The drawing someone makes before they sign in is in
    /// a container of its own, which no widget reads.
    static func writingOption(in container: URL) -> Data.WritingOptions {
        WidgetProjectionKeychain.previews(in: container).isForWidgets && !isAppLockOn
            ? .completeFileProtectionUntilFirstUserAuthentication : .completeFileProtection
    }

    /// Gives the widgets' key and files the protection they have now, when 1.0.2 or older saved them
    /// or App lock has been switched since. Their content stays as it is, so no widget goes empty.
    /// iOS refuses this while it keeps them closed. The next widget reload, or visit to the app, then
    /// tries again. Nothing is created and nothing is removed. `others` are files outside `container`.
    static func updateProtection(
        in container: URL, and others: [String] = [], appLock: () -> Bool = { isAppLockOn }
    ) {
        var before: Bool
        repeat {
            before = appLock()
            try? WidgetProjectionKeychain.previews(in: container).updateAccess(appLock: before)
            let wanted: FileProtectionType = before ? .complete : .completeUntilFirstUserAuthentication
            for path in savedFiles(in: container) + others {
                let current = try? FileManager.default.attributesOfItem(atPath: path)[.protectionKey]
                guard current as? FileProtectionType != wanted else { continue }
                try? FileManager.default.setAttributes([.protectionKey: wanted], ofItemAtPath: path)
            }
            // The app can switch App lock while a widget is in here, and the last one to finish must be right.
        } while before != appLock()
    }

    /// Whether iOS keeps something the widgets draw closed right now. It opens without the app, so a
    /// widget that finds nothing to show for this reason has to look again soon.
    static func isClosed(in container: URL) -> Bool {
        // Signing out removes the files, so files without settings mean that iOS can't read the settings yet.
        guard settings != nil else { return !savedFiles(in: container).isEmpty }
        guard !isAppLockOn else { return false }
        return WidgetProjectionKeychain.previews(in: container).isClosed || savedFiles(in: container).contains {
            let file = open($0, O_RDONLY)
            guard file < 0 else {
                close(file)
                return false
            }
            return errno == EPERM
        }
    }

    private static func savedFiles(in container: URL) -> [String] {
        let files = FileManager.default
        let folder = container.appending(path: previews).path
        let drawings = (try? files.contentsOfDirectory(atPath: folder)) ?? []
        return widgetPaths.map { container.appending(path: $0).path }.filter { files.fileExists(atPath: $0) }
            + drawings.map { "\(folder)/\($0)" }
    }

    /// Use the validated path the reader requested as the associated data.
    /// Moving one file over another must never display a different drawing.
    private static func context(for path: String) -> Data {
        Data("paeonia.widget.v1/\(path)".utf8)
    }

    private static func relativePath(of url: URL, in container: URL, writing: Bool) throws -> String {
        let root = container.pathComponents
        let parts = url.pathComponents
        guard url.isFileURL, container.isFileURL, parts.starts(with: root) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let suffix = parts.dropFirst(root.count)
        let relative = suffix.joined(separator: "/")
        guard widgetPaths.contains(relative)
            || relative == "Widget/partner-weather"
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
        return relative
    }

    private static func require(_ type: FileAttributeType, at url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == type else { throw CocoaError(.fileReadNoPermission) }
    }
}
