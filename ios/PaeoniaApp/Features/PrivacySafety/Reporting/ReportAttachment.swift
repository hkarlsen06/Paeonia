import CryptoKit
import Foundation

/// The upload is unreadable until the report names this opening. A different target, operation,
/// asset or preview cannot reuse the blob. This format is independent of all relationship keys.
nonisolated struct ReportAttachment: Sendable {
    let ciphertext: Data
    let contentType: String
    private let opening: Data
    private let ciphertextSHA256: String
    private let binding: Binding

    struct Binding: Equatable, Sendable {
        let reporter: UUID
        let target: PrivacyReportTarget
        let operation: UUID
        let revision: UUID?
        let source: UUID
        let mime: String
        let size: Int
        let sha256: String

        init(
            reporter: UUID, target: PrivacyReportTarget, operation: UUID,
            revision: UUID?, file: ReportEvidenceItem.File
        ) {
            self.reporter = reporter
            self.target = target
            self.operation = operation
            self.revision = revision
            source = file.sourceAssetID
            mime = file.mimeType
            size = file.byteCount
            sha256 = file.sha256
        }

        var transcript: String {
            [
                "report-file1", reporter.encryptionID, target.kind, target.id.encryptionID, "-",
                operation.encryptionID, revision?.encryptionID ?? "-", source.encryptionID, mime, String(size), sha256
            ].joined(separator: ".")
        }
    }

    init(_ file: ReportEvidenceItem.File, binding: Binding) throws {
        guard file.sourceAssetID == binding.source, file.mimeType == binding.mime,
              file.byteCount == binding.size, file.sha256 == binding.sha256 else {
            throw ContentProtectionError.wrongContext
        }
        let bytes = try file.contents()
        try Task.checkCancellation()
        let key = SymmetricKey(size: .bits256)
        let aad = Data(binding.transcript.utf8)
        let box = try AES.GCM.seal(bytes, using: key, authenticating: aad)
        guard let combined = box.combined else { throw ContentProtectionError.malformed }
        self.binding = binding
        opening = key.encryptionBytes
        ciphertext = combined
        ciphertextSHA256 = SHA256.hash(data: combined).paeoniaHexString
        // The storage service records this opaque commitment. An upload without a submission
        // carries neither an opening nor a fingerprint of the readable file.
        let proof = HMAC<SHA256>.authenticationCode(
            for: Data((binding.transcript + "." + ciphertextSHA256).utf8),
            using: SymmetricKey(data: opening.base64EncodedData())
        )
        contentType = "application/vnd.paeonia.report1." + proof.paeoniaHexString
    }

    func disclosed(storageID: String) -> DisclosedReportEvidence.Upload {
        .init(
            sourceAssetID: binding.source, storageID: storageID, mimeType: binding.mime, byteSize: binding.size,
            sha256: binding.sha256, ciphertextSHA256: ciphertextSHA256, opening: opening, revision: binding.revision
        )
    }
}
