import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct DailyProtectionFirstDayTests {
    typealias Wire = DailyProtectionTests
    typealias Row = Wire.Row

    @Test func anExplicitPairedSaveSignsTheCurrentAnswerAndTheRevisionItReplaces() throws {
        let (owner, partner) = try EncryptionFixture.makePair()
        let id = try owner.requireIdentity()
        let instance = UUID()
        let answer = UUID()
        let previous = UUID()
        let revision = UUID()
        let path = "firstDay:save_first_day_answer"
        var args: Row = [
            "p_expected_owner_id": id.userID.uuidString, "p_expected_couple_id": try #require(id.coupleID).uuidString,
            "p_question_version_id": UUID().uuidString, "p_text": "The last train",
            "p_answer_id": answer.uuidString, "p_instance_id": instance.uuidString,
            "p_client_operation_id": revision.uuidString, "p_previous_revision": previous.uuidString,
        ]
        let result = try Wire.request(path, args, owner)
        #expect(result["p_expected_owner_id"] == nil && result["p_expected_couple_id"] == nil)
        let sealed = try #require(result["p_text"] as? String)
        let proof = try #require(result["p_edit_proof"] as? String)
        let object = answer.encryptionID + ":" + instance.encryptionID
        let field = ContentBinding("daily_text", object: object, revision: revision.encryptionID, audience: .gated)
        #expect(try partner.openText(sealed, for: field, author: id.userID) == "The last train")
        #expect(try owner.inspect(proof).binding == ContentBinding(
            "first_day_edit", object: object,
            revision: revision.encryptionID + ":" + previous.encryptionID, audience: .gated
        ))
        args["p_expected_couple_id"] = UUID().uuidString
        #expect(throws: ContentProtectionError.wrongContext) { _ = try Wire.request(path, args, owner) }
    }

    @Test func aPersonalDraftReopensOnlyForItsAuthorAndGrantsOnlyThePinnedQuestionAfterVerification() throws {
        let pair = EncryptionFixture.Pair()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        let paired = pair.session(for: pair.alice)
        owner.install(EncryptionSession(
            identity: EncryptionIdentity(userID: pair.alice.id, deviceID: pair.alice.device, coupleID: nil,
                                         partnerID: nil, epochID: nil),
            archiveID: paired.archiveID, archiveKey: paired.archiveKey, signingKey: paired.signingKey,
            archives: paired.archives, epochs: [:], signers: [pair.alice.device: pair.alice.signer]
        ))
        let partner = PaeoniaEncryption()
        partner.install(pair.session(for: pair.bob))
        let version = UUID()
        let revision = UUID()
        let answer = UUID()
        let instance = UUID()
        let body = "Meet me under the old tree"
        let sealed = try checkPersonalDraft(owner, partner: partner, version: version, revision: revision, body: body)
        let grant = "firstDay:grant_first_day_answer"
        let request: Row = [
            "p_couple_id": pair.couple.uuidString, "p_partner_user_id": pair.bob.id.uuidString,
            "p_instance_id": instance.uuidString, "p_answer_id": answer.uuidString,
            "p_answer_revision": revision.uuidString,
            "p_text": sealed, "p_question_version_id": version.uuidString, "p_expected_epoch": pair.epoch.uuidString,
        ]
        #expect(throws: ContentProtectionError.wrongContext) { _ = try Wire.request(grant, request, owner) }
        owner.lock()
        #expect(throws: ContentProtectionError.locked) { _ = try Wire.request(grant, request, owner) }

        owner.install(paired)
        let published = try Wire.request(grant, request, owner)
        let retry = try Wire.request(grant, request, owner)
        #expect(NSDictionary(dictionary: published).isEqual(to: retry))
        #expect(published["p_question_version_id"] == nil && published["p_expected_epoch"] == nil)
        let shared = try #require(published["p_text"] as? String)
        #expect(shared.hasPrefix("p1.g.") && shared != sealed && !shared.contains(body))
        let target = ContentBinding("daily_text", object: answer.encryptionID + ":" + instance.encryptionID,
                                    revision: revision.encryptionID, audience: .gated)
        #expect(try partner.openText(shared, for: target, author: pair.alice.id) == body)
        try checkMismatches(request, owner: owner, version: version, revision: revision)
    }

    private func checkPersonalDraft(
        _ owner: PaeoniaEncryption, partner: PaeoniaEncryption, version: UUID, revision: UUID, body: String
    ) throws -> String {
        let initial: Row = [
            "p_expected_owner_id": try owner.requireIdentity().userID.uuidString,
            "p_question_version_id": version.uuidString, "p_client_operation_id": revision.uuidString, "p_text": body,
        ]
        let args = try Wire.request("firstDay:save_first_day_answer", initial, owner)
        #expect(throws: ContentProtectionError.wrongContext) {
            _ = try Wire.request("firstDay:save_first_day_answer", initial, partner)
        }
        let sealed = try #require(args["p_text"] as? String)
        #expect(sealed.hasPrefix("p1.p.") && !sealed.contains(body))
        #expect(sealed.split(separator: ".")[11] == "-")
        let header = try owner.inspect(sealed)
        #expect(header.epoch == nil && header.couple == nil)
        let question: Row = [
            "answer_text": sealed, "question_version_id": version.uuidString, "answer_revision": revision.uuidString,
        ]
        let draft: Row = ["question": question, "drawing": NSNull()]
        let saved = try #require(Wire.response("firstDay:start_first_day_draft", draft, owner) as? Row)
        #expect((saved["question"] as? Row)?["answer_text"] as? String == body)
        #expect(throws: ContentProtectionError.wrongContext) {
            _ = try Wire.live("firstDay:get_first_day_draft", draft, partner)
        }
        return sealed
    }

    private func checkMismatches(_ request: Row, owner: PaeoniaEncryption, version: UUID, revision: UUID) throws {
        let grant = "firstDay:grant_first_day_answer"
        for key in [
            "p_couple_id", "p_partner_user_id", "p_expected_epoch", "p_answer_revision",
            "p_question_version_id", "p_text",
        ] {
            var wrong = request
            wrong[key] = UUID().uuidString
            #expect(throws: ContentProtectionError.self) { _ = try Wire.request(grant, wrong, owner) }
        }
        var forged = request
        forged["p_text"] = try owner.sealText("not a gift", for: ContentBinding(
            "private_note", object: version.encryptionID, revision: revision.encryptionID, audience: .personal
        ))
        #expect(throws: ContentProtectionError.wrongContext) { _ = try Wire.request(grant, forged, owner) }
    }
}
