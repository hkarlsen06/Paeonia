import Foundation

/// File housekeeping for the widget files in the App Group container.
nonisolated enum WidgetPreviewFiles {
    static let privatePaths = [
        PaeoniaAppGroup.widgetPayloadPath, PaeoniaAppGroup.widgetPreviewsDirectory,
        LockScreenCache.relativePath,
        PaeoniaAppGroup.communicationPartnerAvatarPath, WidgetPrivateDetails.path, WidgetSavedDates.path,
        SavedPartnerWeather.path, WidgetProjectionApproval.path,
    ]

    /// See `WidgetProjection.updateProtection`. The app's own copy of the drawing follows the widgets'
    /// files, so a drawing that arrives while the phone is locked can take its place.
    static func updateProtection() {
        guard let container = PaeoniaAppGroup.containerURL else { return }
        let drawing = WidgetCanvasService.defaultCanonicalDrawingURL()?.path
        WidgetProjection.updateProtection(in: container, and: [drawing].compactMap(\.self))
    }

    /// Revoke retained previews before deleting the files a reader can still find.
    static func removeWidgetVisibleFiles(in containerURL: URL, fileManager: FileManager) -> Bool {
        // A partial cleanup also warrants a widget reload.
        (try? revokeWidgetVisibleFiles(in: containerURL, fileManager: fileManager)) ?? true
    }

    static func revokeWidgetVisibleFiles(in containerURL: URL, fileManager: FileManager) throws -> Bool {
        try WidgetPayloadFileLock.removing(in: containerURL) {
            var failure: (any Error)?
            do {
                try WidgetProjectionKeychain.previews(in: containerURL).remove()
            } catch {
                failure = error
            }
            var removed = false
            for path in privatePaths {
                let url = containerURL.appending(path: path)
                do {
                    try fileManager.removeItem(at: url)
                    removed = true
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    failure = failure ?? error
                }
            }
            if let failure { throw failure }
            return removed
        }
    }

    static func resetSavedDrawing(
        at drawing: URL, owner: UUID, couple: UUID?, pendingStore: WidgetPendingUploadStore
    ) throws {
        let directory = drawing.deletingLastPathComponent()
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return
        }
        let name = drawing.lastPathComponent
        for file in files where file.lastPathComponent.hasPrefix(".\(name).") && file.pathExtension == "staged" {
            try FileManager.default.removeItem(at: file)
        }
        guard files.contains(where: { $0.lastPathComponent == name }) else { return }
        try pendingStore.withPendingForReset { pending in
            if let pending,
               try WidgetCanvasUploadService.sha256Hex(of: Data(contentsOf: drawing)) == pending.contentHash {
                try requireOwner(of: pending, owner: owner, couple: couple)
                return
            }
            try FileManager.default.removeItem(at: drawing)
        }
    }

    private static func requireOwner(of pending: WidgetPendingUploadSnapshot, owner: UUID, couple: UUID?) throws {
        // An earlier build can have a reservation before the separate owner stamp.
        let receipt = pending.progress?.reservation?.context.map(WidgetUploadOwner.init)
        guard let saved = pending.uploadOwner ?? receipt, saved.userID == owner,
              pending.isFirstDay ? saved.coupleID == nil : (couple != nil && saved.coupleID == couple) else {
            throw WidgetCanvasError.unclaimedPendingDrawing
        }
        if let receipt {
            let originalCouple = pending.progress?.personal == true ? nil : saved.coupleID
            guard receipt.userID == owner, receipt.coupleID == originalCouple else {
                throw WidgetCanvasError.unclaimedPendingDrawing
            }
        }
    }

    /// Preview names include the revision so a new timeline never points at the
    /// same URL as stale image bytes. Cleanup starts only after the new payload
    /// is atomically visible and keeps recent revisions for old timeline
    /// entries; a crash can leave an orphan but cannot break the current payload.
    static func removeExpiredUnreferencedPreviews(
        keeping referencedPaths: Set<String>,
        previewsURL: URL,
        olderThan expirationDate: Date,
        fileManager: FileManager
    ) {
        guard let files = try? fileManager.contentsOfDirectory(
            at: previewsURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for fileURL in files {
            let relativePath = "\(PaeoniaAppGroup.widgetPreviewsDirectory)/\(fileURL.lastPathComponent)"
            let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .contentModificationDateKey]
            )
            guard !referencedPaths.contains(relativePath),
                  values?.isRegularFile == true,
                  let modifiedAt = values?.contentModificationDate,
                  modifiedAt <= expirationDate
            else {
                continue
            }
            try? fileManager.removeItem(at: fileURL)
        }
    }
}
