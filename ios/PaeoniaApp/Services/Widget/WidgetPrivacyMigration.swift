import Foundation

/// Removes what an earlier version left for a widget this one no longer has.
nonisolated enum WidgetPrivacyMigration {
    /// 1.0.2 and earlier had a widget for a photo from the partner. Its files must not outlive it.
    static func removeWidgetPhotos() {
        guard let container = PaeoniaAppGroup.containerURL else { return }
        let files = FileManager.default
        var leftovers = ["Widget/photo.json", "Widget/photo"].map { container.appending(path: $0) }
        if let root = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            leftovers.append(root.appending(path: "WidgetPhotoCache"))
        }
        for url in leftovers { try? files.removeItem(at: url) }
        UserDefaults.standard.removeObject(forKey: "paeonia.widgetPhoto.homeButtonHidden")
    }
}
