import CryptoKit
import Foundation

nonisolated struct DataExportTransfer {
    let export: DataExport
    let encryption: PaeoniaEncryption
    let downloader: any DataExportFileDownloading
    let current: @Sendable () async throws -> DataExport?
    var owner: DataExportOwner?

    @concurrent
    func download(
        links: [DataExportDownloadLink],
        proof: String,
        renew: (@Sendable () async throws -> [DataExportDownloadLink])? = nil,
        onProgress: @escaping @Sendable (DataExportDownloadProgress) -> Void
    ) async throws -> DataExportReceipt {
        try validate(links)
        do {
            let generation = encryption.accessGeneration
            let access = try await authorizedEncryption()
            defer { if export.ownerArchiveID != nil { access.lock() } }
            let identity = try identity(access)
            let workspace = try DataExportWorkspace()
            let assembly = DataExportAssembly(
                export: export, names: links.map(\.fileName), workspace: workspace, encryption: access
            )
            var authorized = links
            var received: Int64 = 0
            for index in links.indices {
                try Task.checkCancellation()
                if authorized[index].expiresAt <= .now, let renew {
                    let fresh = try await renew()
                    try validate(fresh)
                    guard fresh.elementsEqual(links, by: { $0.samePart(as: $1) }) else {
                        throw DataExportServiceError.integrity
                    }
                    authorized = fresh
                }
                let link = authorized[index]
                guard link.expiresAt > .now else { throw DataExportServiceError.notAvailable }
                let progress = progressHandler(for: link, received: received, report: onProgress)
                let url = try await downloader.download(link, proof: proof, to: workspace.staging, onBytes: progress)
                defer { try? FileManager.default.removeItem(at: url) }
                try Task.checkCancellation()
                guard generation == encryption.accessGeneration else { throw DataExportServiceError.notAvailable }
                try assembly.append(url, link: link)
                received += link.byteSize
                progress(link.byteSize)
            }
            let receipt = try assembly.finish(identity: identity, generation: generation)
            try await recheck(receipt)
            return receipt
        } catch {
            throw Self.transferError(error)
        }
    }

    private static func transferError(_ error: Error) -> Error {
        if Task.isCancelled { return CancellationError() }
        if diskFull(error) { return DataExportServiceError.diskFull }
        if let failure = error as? ContentProtectionError, failure == .revoked || failure == .locked {
            return DataExportServiceError.notAvailable
        }
        if error is ContentProtectionError || error is DecodingError || error is CryptoKitError ||
            error is EncryptedMediaStream.Failure {
            return DataExportServiceError.integrity
        }
        return error
    }

    private func progressHandler(
        for link: DataExportDownloadLink,
        received: Int64,
        report: @escaping @Sendable (DataExportDownloadProgress) -> Void
    ) -> @Sendable (Int64) -> Void {
        { bytes in
            let fraction = Double(received + bytes) / Double(export.byteSize)
            report(.init(part: link.partNumber, partCount: export.partCount, fraction: fraction))
        }
    }

    func recheck(_ receipt: DataExportReceipt) async throws {
        try Task.checkCancellation()
        guard receipt.export == export, try await current() == export, export.isReady(),
              receipt.files.allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }) else {
            throw DataExportServiceError.notAvailable
        }
        // Recheck the installation after assembly and again immediately before the share sheet.
        // A pending receipt retains the device identity, never the recovered archive or its secret.
        let access = try await authorizedEncryption()
        defer { if export.ownerArchiveID != nil { access.lock() } }
        guard try identity(access) == receipt.identity, receipt.generation == encryption.accessGeneration,
              export.isReady() else {
            throw DataExportServiceError.notAvailable
        }
        try Task.checkCancellation()
    }

    private func authorizedEncryption() async throws -> PaeoniaEncryption {
        guard export.ownerArchiveID != nil else { return encryption }
        guard let owner else { return .inMemory() }
        return try await owner.unlock(export)
    }

    private func identity(_ access: PaeoniaEncryption) throws -> EncryptionIdentity? {
        do {
            let identity = try access.requireIdentity()
            guard identity.userID == export.userID else { throw DataExportServiceError.notAvailable }
            return identity
        } catch ContentProtectionError.locked {
            // A person without a device key can still request available account and activity data.
            return nil
        }
    }

    private func validate(_ links: [DataExportDownloadLink]) throws {
        guard export.deviceAssembly, export.isReady(), export.byteSize > 0,
              let first = links.first, links.count == export.partCount else {
            throw DataExportServiceError.notAvailable
        }
        guard export.rowCount > 0, export.fileCount >= 0, export.skippedFileCount >= 0,
              export.fileCount <= Int.max - export.skippedFileCount else { throw DataExportServiceError.integrity }
        var total: Int64 = 0
        let prefix = String(first.fileName.prefix(26))
        guard prefix.wholeMatch(of: /Paeonia-my-data-[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else {
            throw DataExportServiceError.integrity
        }
        for (index, link) in links.enumerated() {
            let number = index + 1
            let suffix = links.count == 1 ? "" : "-part-\(number)-of-\(links.count)"
            guard link.exportID == export.id, link.userID == export.userID, link.partNumber == number,
                  link.scopeHash == first.scopeHash, link.scopeHash.isDigest, link.sha256.isDigest,
                  link.byteSize > 4, link.byteSize <= DataExportPart.maximumBytes,
                  link.fileName == "\(prefix)\(suffix).zip", !link.fileName.contains("/"),
                  !link.fileName.contains("\\") else { throw DataExportServiceError.integrity }
            total += link.byteSize
        }
        guard total == export.byteSize else { throw DataExportServiceError.integrity }
    }

    private static func diskFull(_ error: Error) -> Bool {
        var cause: NSError? = error as NSError
        for _ in 0..<5 {
            guard let error = cause else { return false }
            if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError ||
                error.domain == NSPOSIXErrorDomain && error.code == ENOSPC { return true }
            cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

nonisolated private extension String {
    var isDigest: Bool {
        utf8.count == 64 && utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
