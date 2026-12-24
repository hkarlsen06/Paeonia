import Foundation
import WidgetKit

/// Remove pre-encryption projections before the widget can read an old account.
/// Never remove the app's canonical drawing or its unsent upload on an upgrade.
nonisolated enum WidgetPrivacyMigration {
    static func prepare() {
        _ = WidgetSyncIdentityStore.shared
        _ = WidgetPendingUploadStore.shared.pendingSnapshot
        _ = WelcomeDrawingStorage.pendingUploads.pendingSnapshot
        guard let container = PaeoniaAppGroup.containerURL,
              let defaults = UserDefaults(suiteName: PaeoniaAppGroup.identifier) else { return }
        removeWidgetPhotos(in: container)
        let version = "paeonia.widget.sealedProjections.v1"
        guard !defaults.bool(forKey: version) else { return }
        let removed = WidgetPreviewFiles.removeWidgetVisibleFiles(in: container, fileManager: .default)
        if protectExistingDrawings(), WidgetPreviewFiles.privatePaths.allSatisfy({
            !FileManager.default.fileExists(atPath: container.appending(path: $0).path)
        }) {
            defaults.set(true, forKey: version)
        }
        if removed { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// 1.0.2 and earlier had a widget for a photo from the partner. Its files must not outlive it.
    private static func removeWidgetPhotos(in container: URL) {
        let files = FileManager.default
        var leftovers = ["Widget/photo.json", "Widget/photo"].map { container.appending(path: $0) }
        if let root = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            leftovers.append(root.appending(path: "WidgetPhotoCache"))
        }
        for url in leftovers { try? files.removeItem(at: url) }
        UserDefaults.standard.removeObject(forKey: "paeonia.widgetPhoto.homeButtonHidden")
    }

    private static func protectExistingDrawings() -> Bool {
        let files = FileManager.default
        guard let root = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return false }
        do {
            for directory in ["WidgetCanvas", "WelcomeDrawing"] {
                var folder = root.appending(path: directory)
                guard files.fileExists(atPath: folder.path) else { continue }
                var attributes = URLResourceValues()
                attributes.isExcludedFromBackup = true
                try folder.setResourceValues(attributes)
                let drawing = folder.appending(path: "current.pkdrawing")
                if files.fileExists(atPath: drawing.path) {
                    try files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: drawing.path)
                }
                if directory == "WelcomeDrawing" {
                    _ = WidgetPreviewFiles.removeWidgetVisibleFiles(in: folder, fileManager: files)
                }
            }
            return true
        } catch {
            return false
        }
    }
}
