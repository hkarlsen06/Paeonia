import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct ReportAttachmentTests {
    @Test func onlyAnExplicitOpeningForThisSubmissionOpensTheUpload() throws {
        let marker = Data("synthetic photo bytes".utf8)
        let file = try ReportEvidenceItem.File(sourceAssetID: UUID(), kind: .photo, mimeType: "image/png", data: marker)
        let target = PrivacyReportTarget.threadMessage(messageID: UUID(), sentAt: .now, hasMedia: true)
        let reporter = UUID()
        let revision = UUID()
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let binding = ReportAttachment.Binding(
            reporter: reporter, target: target, operation: operation.id, revision: revision, file: file
        )
        let attachment = try ReportAttachment(file, binding: binding)
        try verifyChangedSource(file, binding: binding)
        let selected = attachment.disclosed(storageID: "synthetic")
        let digest = SHA256.hash(data: marker).paeoniaHexString
        let ciphertext = attachment.ciphertext
        #expect(ciphertext.count == marker.count + 28)
        #expect(!ciphertext.contains(marker))
        #expect(selected.sha256 == digest)
        #expect(selected.ciphertextSHA256 == SHA256.hash(data: ciphertext).paeoniaHexString)
        #expect(selected.opening.count == 32)
        #expect(!attachment.contentType.contains(digest))
        #expect(!attachment.contentType.contains(selected.opening.base64EncodedString()))

        // Assemble this independently from the operation, source and exact bytes that were shown.
        let transcript = [
            "report-file1", reporter.encryptionID, "thread_message", target.id.encryptionID, "-",
            operation.id.encryptionID, revision.encryptionID, file.sourceAssetID.encryptionID,
            "image/png", String(marker.count), digest
        ].joined(separator: ".")
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data((transcript + "." + selected.ciphertextSHA256).utf8),
            using: SymmetricKey(data: selected.opening.base64EncodedData())
        )
        #expect(attachment.contentType == "application/vnd.paeonia.report1." + mac.paeoniaHexString)
        try verifyScope(
            selected, ciphertext: ciphertext, transcript: transcript, marker: marker,
            fields: [reporter, target.id, operation.id, revision, file.sourceAssetID]
        )
        let fresh = try ReportAttachment(file, binding: binding)
        #expect(fresh.ciphertext != ciphertext)
        #expect(fresh.disclosed(storageID: "next").opening != selected.opening)
        try verifyFinalOpening(selected, target: target, operation: operation, revision: revision)
    }

    private func verifyChangedSource(_ file: ReportEvidenceItem.File, binding: ReportAttachment.Binding) throws {
        let other = try ReportEvidenceItem.File(
            sourceAssetID: file.sourceAssetID, kind: .photo, mimeType: file.mimeType, data: Data([1])
        )
        #expect(throws: ContentProtectionError.wrongContext) { try ReportAttachment(other, binding: binding) }
    }

    private func verifyScope(
        _ selected: DisclosedReportEvidence.Upload, ciphertext: Data, transcript: String,
        marker: Data, fields: [UUID]
    ) throws {
        let key = SymmetricKey(data: selected.opening)
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        let clear = try AES.GCM.open(box, using: key, authenticating: Data(transcript.utf8))
        #expect(clear == marker)
        for field in fields {
            let moved = transcript.replacingOccurrences(of: field.encryptionID, with: UUID().encryptionID)
            #expect(throws: (any Error).self) {
                try AES.GCM.open(box, using: key, authenticating: Data(moved.utf8))
            }
        }
    }

    private func verifyFinalOpening(
        _ selected: DisclosedReportEvidence.Upload, target: PrivacyReportTarget,
        operation: SyncClientOperation, revision: UUID
    ) throws {
        let request = SubmitReportAndLeaveRequest(
            target: target, reason: .privacy, note: nil, blockPartner: false, evidence: [.file(selected)],
            operation: operation
        )
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        let part = try #require((object?["p_evidence"] as? [[String: Any]])?.first)
        #expect(part["opening"] as? String == selected.opening.base64EncodedString())
        #expect(part["ciphertext_sha256"] as? String == selected.ciphertextSHA256)
        #expect((part["revision"] as? String).flatMap(UUID.init(uuidString:)) == revision)
    }

    @Test(arguments: [ReportEvidenceItem.FileKind.photo, .voice])
    func largePreviewsUseProtectedFilesAndCannotBeSentAfterPurge(kind: ReportEvidenceItem.FileKind) throws {
        let bytes = Data(repeating: 42, count: 1_048_577)
        let file = try ReportEvidenceItem.File(
            sourceAssetID: UUID(), kind: kind, mimeType: kind == .voice ? "audio/mp4" : "image/jpeg", data: bytes
        )
        let url = try #require(file.preview?.url)
        #expect(file.movie == nil)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(file.data == bytes)
        #expect(try file.contents() == bytes)
        try FileManager.default.removeItem(at: url)
        #expect(throws: (any Error).self) { try file.contents() }
    }

    @Test func videoPreviewExcludesBackupsAndCannotBeReplacedAfterSelection() throws {
        let marker = Data("synthetic video bytes".utf8)
        let url: URL
        do {
            let file = try ReportEvidenceItem.File(
                sourceAssetID: UUID(), kind: .video, mimeType: "video/mp4", data: marker
            )
            url = try #require(file.movie?.url)
            #expect(file.data == nil)
            #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            #expect(try file.contents() == marker)
            try Data(repeating: 0, count: marker.count).write(to: url)
            #expect(throws: ContentProtectionError.wrongContext) { try file.contents() }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
