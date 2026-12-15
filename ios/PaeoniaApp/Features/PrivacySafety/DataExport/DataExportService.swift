import CryptoKit
import Foundation

/// Requests an authorized export and assembles readable ZIP files on this device.
nonisolated struct DataExportService {
    private let client: PaeoniaConvexClient
    private let downloader: any DataExportFileDownloading
    private let language: String
    private let owner: DataExportOwner

    init(
        client: PaeoniaConvexClient,
        downloader: any DataExportFileDownloading = URLSessionDataExportDownloader(),
        language: String = Locale.preferredLanguages.first ?? "en",
        ownerVault: (@Sendable (UUID) throws -> EncryptionVault)? = nil
    ) {
        self.client = client
        self.downloader = downloader
        self.language = language
        owner = DataExportOwner(vault: ownerVault ?? { user in
            let storage = try EncryptionKeychain(
                user: user, deployment: client.deploymentURL, installation: EncryptionKeychain.installationID()
            )
            return EncryptionVault(user: user, storage: storage)
        }, read: { proof in
            try await client.query("dataExportStatus:get_export_keys", args: proof)
        })
    }

    func loadExport() async throws -> DataExport? {
        let row: RemoteDataExport? = try await client.query("dataExportStatus:get_data_export")
        return row?.export
    }

    /// Starts a copy, or returns the one that is already being built. Throws
    /// `DataExportServiceError.limitReached` after three copies in a day.
    func requestExport(includeFiles: Bool) async throws -> DataExport {
        do {
            let row: RemoteDataExport = try await client.mutation(
                "dataExport:request_data_export",
                args: RequestArguments(includeFiles: includeFiles, language: language)
            )
            return row.export
        } catch let error as PaeoniaConvexError {
            if case .server(code: "53300", message: _) = error {
                throw DataExportServiceError.limitReached
            }
            throw error
        }
    }

    /// The links only work with a fresh proof sent separately in a request header.
    func downloadFiles(
        of export: DataExport,
        onProgress: @escaping @Sendable (DataExportDownloadProgress) -> Void
    ) async throws -> DataExportReceipt {
        guard export.isReady() else { throw DataExportServiceError.notAvailable }
        let proof = SymmetricKey(size: .bits256).encryptionBytes.paeoniaHexString
        let hash = SHA256.hash(data: Data(proof.utf8)).paeoniaHexString
        let issue: @Sendable () async throws -> [DataExportDownloadLink] = {
            try await links(for: export, hash: hash)
        }
        return try await transfer(export).download(
            links: issue(), proof: proof, renew: issue, onProgress: onProgress
        )
    }

    private func links(for export: DataExport, hash: String) async throws -> [DataExportDownloadLink] {
        let links: [DataExportDownloadLink]
        do {
            links = try await client.mutation(
                "dataExport:create_data_export_download_links",
                args: ExportArguments(exportID: export.id, proofHash: hash)
            )
        } catch let error as PaeoniaConvexError {
            if case .server(code: PaeoniaConvexError.accessDeniedCode, message: _) = error {
                throw DataExportServiceError.notAvailable
            }
            throw error
        }
        return links.sorted { $0.partNumber < $1.partNumber }
    }

    func transfer(_ export: DataExport) -> DataExportTransfer {
        DataExportTransfer(
            export: export, encryption: client.encryption, downloader: downloader, current: loadExport, owner: owner
        )
    }

    /// Deletes the copy from the server before it expires.
    func deleteExport(_ export: DataExport) async throws {
        try await client.mutation(
            "dataExport:delete_data_export",
            args: ExportArguments(exportID: export.id)
        )
    }
}

nonisolated private struct RequestArguments: Encodable {
    let includeFiles: Bool
    let language: String
    let deviceAssembly = true

    enum CodingKeys: String, CodingKey {
        case includeFiles = "p_include_files"
        case language = "p_language"
        case deviceAssembly = "p_device_assembly"
    }
}

nonisolated private struct ExportArguments: Encodable {
    let exportID: UUID
    var proofHash: String?

    enum CodingKeys: String, CodingKey {
        case exportID = "p_export_id"
        case proofHash = "p_proof_hash"
    }
}

nonisolated enum DataExportServiceFactory {
    static func makeDefault() -> DataExportService? {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return nil
        }

        return DataExportService(client: client)
    }
}
