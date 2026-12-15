import Foundation
import Testing
@testable import PaeoniaApp

/// The reporter's phone opens the evidence with bindings it builds from the reported target, and a
/// server row that names another author, item or version shows nothing.
struct ReportEvidenceTests {
    @Test func attachmentPreviewPinsTheExpectedPurposeAuthorAndParentOrExactAsset() throws {
        let author = UUID()
        let asset = UUID()
        let chat = PrivacyReportTarget.threadMessage(messageID: UUID(), sentAt: .now, hasMedia: true)
        let daily = PrivacyReportTarget.dailyAnswer(answerID: UUID(), sentAt: .now, hasMedia: true)
        let letter = PrivacyReportTarget.letter(letterID: UUID(), sentAt: .now, hasMedia: true)
        let direct = PrivacyReportTarget.mediaAsset(assetID: asset, sentAt: .now)
        func context(
            _ target: PrivacyReportTarget, _ purpose: MediaReadContext.Purpose, _ media: String = "image"
        ) -> MediaReadContext? {
            let file = ReportEvidenceSourceRow.File(
                mediaAssetID: asset, mediaType: media, uploadPurpose: purpose.rawValue
            )
            let result = ReportEvidenceReader.download(for: file, target: target, author: author)
            guard case let .attachment(context) = result?.use else { return nil }
            return context
        }
        #expect(context(chat, .chat) == .init(.chat, parentID: chat.id, authorID: author))
        #expect(context(chat, .chat, "video") == MediaReadContext(.chat, parentID: chat.id, authorID: author).video)
        #expect(context(chat, .voice, "voice") == .init(.voice, parentID: chat.id, authorID: author))
        #expect(context(daily, .voice, "voice") == .init(.voice, parentID: daily.id, authorID: author))
        #expect(context(daily, .daily) == .init(.daily, parentID: daily.id, authorID: author))
        #expect(context(letter, .letter) == .init(.letter, parentID: letter.id, authorID: author))
        #expect(context(direct, .widgetPhoto) == .init(.widgetPhoto, authorID: author))
        #expect(context(.mediaAsset(assetID: UUID(), sentAt: .now), .widgetPhoto) == nil)
        #expect(context(.conduct(userID: author), .chat) == nil)
        #expect(context(chat, .story) == nil)
        #expect(context(chat, .daily) == nil)
        #expect(context(letter, .voice, "voice") == nil)
        #expect(context(daily, .chat) == nil)
        #expect(context(daily, .daily, "video") == nil)
    }

    private func row(
        kind: String, reported: UUID, revision: UUID?, texts: [[String: String]], files: [[String: String]] = []
    ) throws -> ReportEvidenceSourceRow {
        var object: [String: Any] = [
            "target_kind": kind, "reported_user_id": reported.encryptionID, "texts": texts, "files": files,
        ]
        if let revision { object["revision"] = revision.encryptionID }
        return try JSONDecoder().decode(
            ReportEvidenceSourceRow.self, from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private func read(
        _ row: ReportEvidenceSourceRow, _ target: PrivacyReportTarget, _ encryption: PaeoniaEncryption
    ) throws -> (items: [ReportEvidenceItem], unavailable: Int) {
        try ReportEvidenceReader.texts(row, target: target, encryption: encryption)
    }

    @Test func opensThePartnersMessageAndRefusesSubstitutes() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity().userID
        let message = UUID()
        let revision = UUID()
        let marker = "report-canary-\(UUID())"
        let wire = try alice.sealText(
            marker, for: ContentBinding("thread_body", object: message.encryptionID, revision: revision.encryptionID)
        )
        let target = PrivacyReportTarget.threadMessage(messageID: message, sentAt: .now, hasMedia: false)
        let text = ["field": "body", "value": wire, "object": message.encryptionID]
        func chat(
            _ reported: UUID, _ version: UUID, _ texts: [[String: String]], kind: String = "thread_message"
        ) throws -> ReportEvidenceSourceRow {
            try row(kind: kind, reported: reported, revision: version, texts: texts)
        }

        let opened = try read(chat(author, revision, [text]), target, bob)
        #expect(opened.items == [ReportEvidenceItem(content: .text(field: "body", text: marker))])
        #expect(opened.unavailable == 0)

        // Another message's text, an older version, or another field never shows.
        let other = PrivacyReportTarget.threadMessage(messageID: UUID(), sentAt: .now, hasMedia: false)
        let moved = try read(chat(author, revision, [text]), other, bob)
        #expect(moved.items.isEmpty && moved.unavailable == 1)
        let stale = try read(chat(author, UUID(), [text]), target, bob)
        #expect(stale.items.isEmpty && stale.unavailable == 1)
        var renamed = text
        renamed["field"] = "title"
        let field = try read(chat(author, revision, [renamed]), target, bob)
        #expect(field.items.isEmpty && field.unavailable == 1)

        // The reporter cannot be the one reported, nobody but the partner can be, and the row must
        // be about this kind of target.
        let me = try bob.requireIdentity().userID
        #expect(throws: ContentProtectionError.wrongContext) { try read(chat(me, revision, [text]), target, bob) }
        #expect(throws: ContentProtectionError.wrongContext) { try read(chat(UUID(), revision, [text]), target, bob) }
        #expect(throws: ContentProtectionError.wrongContext) {
            try read(chat(author, revision, [text], kind: "letter"), target, bob)
        }
    }

    @Test func opensAGatedAnswerOnlyForItsOwnQuestion() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity().userID
        let answer = UUID()
        let instance = UUID()
        let revision = UUID()
        let object = "\(answer.encryptionID):\(instance.encryptionID)"
        let binding = ContentBinding("daily_text", object: object, revision: revision.encryptionID, audience: .gated)
        let wire = try alice.sealText("answer-canary", for: binding)
        let target = PrivacyReportTarget.dailyAnswer(answerID: answer, sentAt: .now, hasMedia: false)

        func answerRow(_ object: String) throws -> ReportEvidenceSourceRow {
            try row(kind: "daily_answer", reported: author, revision: revision,
                    texts: [["field": "text", "value": wire, "object": object]])
        }

        let opened = try read(answerRow(object), target, bob)
        #expect(opened.items == [ReportEvidenceItem(content: .text(field: "text", text: "answer-canary"))])

        let otherAnswer = "\(UUID().encryptionID):\(instance.encryptionID)"
        let refused = try read(answerRow(otherAnswer), target, bob)
        #expect(refused.items.isEmpty && refused.unavailable == 1)
    }

    @Test func sendsOnlyWhatIsTurnedOnAndOlderPayloadsWithout() throws {
        let photo = ReportEvidenceItem(content: .file(try ReportEvidenceItem.File(
            sourceAssetID: UUID(), kind: .photo, mimeType: "image/jpeg", data: Data([1, 2, 3])
        )))
        let text = ReportEvidenceItem(content: .text(field: "body", text: "hello"))
        let evidence = ReportEvidence(revision: UUID(), items: [text, photo], unavailableCount: 1)
        #expect(evidence.selecting([photo.id]).items == [photo])
        #expect(evidence.selecting([]).items.isEmpty)

        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SubmitReportAndLeaveRequest(
            target: .conduct(userID: UUID()), reason: .other, note: nil, blockPartner: false, operation: operation
        ))) as? [String: Any]
        #expect(plain?["p_evidence"] == nil && plain?["p_disclosure_version"] == nil)

        let revision = UUID()
        let request = SubmitReportAndLeaveRequest(
            target: .threadMessage(messageID: UUID(), sentAt: .now, hasMedia: false), reason: .other, note: nil,
            blockPartner: false, evidence: [.text(field: "body", text: "hello", revision: revision)],
            operation: operation
        )
        let disclosed = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        #expect(disclosed?["p_disclosure_version"] as? Int == DisclosedReportEvidence.disclosureVersion)
        let items = try #require(disclosed?["p_evidence"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items.first?["kind"] as? String == "text")
        #expect(items.first?["text"] as? String == "hello")
        #expect((items.first?["revision"] as? String).flatMap(UUID.init(uuidString:)) == revision)
    }
}
