import Foundation

/// Shared App Group coordinates used by the app to hand prepared widget content
/// to the Home Screen widget. The widget target reads the same container; keep
/// the identifier and relative paths in sync with `PaeoniaWidgetStore`.
nonisolated enum PaeoniaAppGroup {
    nonisolated static let identifier = "group.no.paeonia.app"

    /// Reload key for the drawing widget timeline.
    nonisolated static let widgetKind = "PaeoniaWidget"

    nonisolated static let widgetPayloadPath = "Widget/current.json"
    nonisolated static let widgetPreviewsDirectory = "Widget/previews"

    /// The App Group copy from older builds is removed by WidgetPrivacyMigration.
    nonisolated static let communicationPartnerAvatarPath = "Notifications/partner-avatar"

    /// Only the app uses this thumbnail for foreground banners and a linked contact.
    nonisolated static var avatarContainer: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    nonisolated static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    nonisolated static func partnerAvatarData() -> Data? {
        guard let containerURL = avatarContainer else { return nil }
        let url = containerURL.appendingPathComponent(communicationPartnerAvatarPath)
        return try? WidgetProjection.read(url, in: containerURL)
    }
}
