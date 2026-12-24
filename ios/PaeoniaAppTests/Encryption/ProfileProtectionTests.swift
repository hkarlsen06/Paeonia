import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct ProfileProtectionTests {
    typealias Row = [String: Any]

    struct Fixture {
        let pair = EncryptionFixture.Pair()
        let alice: PaeoniaEncryption
        let bob: PaeoniaEncryption
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

        init() {
            alice = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "a")))
            bob = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "b")))
            alice.install(pair.session(for: pair.alice))
            bob.install(pair.session(for: pair.bob))
        }

        func state(partnerName: Any, revision: Any, nickname: Any = NSNull(), nicknameRevision: Any = NSNull(),
                   couple: UUID? = nil, partner: UUID? = nil) -> Row {
            [
                "couple_id": (couple ?? pair.couple).uuidString,
                "partner_user_id": (partner ?? pair.alice.id).uuidString,
                "partner_account_name": partnerName, "partner_name_revision": revision,
                "partner_nickname": nickname, "partner_nickname_revision": nicknameRevision,
            ]
        }
    }

    static func protect(_ path: String, _ args: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var arguments = args
        try ProfileProtection.protect(path: path, arguments: &arguments, encryption: encryption)
        return arguments
    }

    static func reveal(_ path: String, _ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        var output = value
        try ProfileProtection.reveal(path: path, value: &output, encryption: encryption)
        return output
    }

    @Test func aNewNameIsSealedForTheOwnerAndTheVerifiedPartnerOnly() throws {
        let fixture = Fixture()
        let path = "identity:update_own_profile"
        let input: Row = ["p_display_name": "  Ada   Marie ", "p_profile_photo_asset_id": NSNull()]
        let args = try Self.protect(path, input, fixture.alice)
        let personal = try #require(args["p_display_name"] as? String)
        let shared = try #require(args["p_shared_display_name"] as? String)
        let revision = try #require(UUID(uuidString: args["p_name_revision"] as? String ?? ""))
        #expect(personal.hasPrefix("p1.p.") && shared.hasPrefix("p1.s."))
        #expect(!personal.contains("Ada") && !shared.contains("Ada"))
        let expected = revision.encryptionID + ":" + fixture.pair.epoch.encryptionID
        #expect(try fixture.alice.inspect(shared).binding.revision == expected)

        let row: Row = [
            "user_id": fixture.pair.alice.id.uuidString, "display_name": personal, "name_revision": revision.uuidString,
        ]
        let own = try #require(try Self.reveal(path, [row], fixture.alice) as? [Row])
        #expect(own.first?["display_name"] as? String == "Ada Marie" && own.first?["name_revision"] == nil)
        #expect(throws: ContentProtectionError.self) { _ = try Self.reveal(path, [row], fixture.bob) }

        let snapshot = ["relationship_state": fixture.state(partnerName: shared, revision: revision.uuidString)]
        let seen = try #require(try Self.reveal("access:get_access_snapshot", [snapshot], fixture.bob) as? [Row])
        let state = try #require(seen.first?["relationship_state"] as? Row)
        #expect(state["partner_account_name"] as? String == "Ada Marie")
        #expect(state["partner_name_revision"] == nil && state["partner_nickname_revision"] == nil)

        for bad in ["", "Ada Marie Lovelace", String(repeating: "a", count: 81), "Ada\u{7}"] {
            #expect(throws: ContentProtectionError.malformed) {
                _ = try Self.protect(path, ["p_display_name": bad], fixture.alice)
            }
        }
    }

    @Test func bootstrapReadsShowNoNameWhileLockedOrUnverifiedButRejectTampering() throws {
        let fixture = Fixture()
        let args = try Self.protect("identity:update_own_profile", ["p_display_name": "Ada"], fixture.alice)
        let personal = try #require(args["p_display_name"] as? String)
        let shared = try #require(args["p_shared_display_name"] as? String)
        let revision = try #require(args["p_name_revision"] as? String)
        let profile: Row = [
            "user_id": fixture.pair.alice.id.uuidString, "display_name": personal, "name_revision": revision,
        ]
        let launch: Row = [
            "profile": profile,
            "access": ["relationship_state": fixture.state(partnerName: shared, revision: revision)],
        ]

        fixture.alice.lock()
        let locked = try #require(try Self.reveal("identity:launch", launch, fixture.alice) as? Row)
        #expect((locked["profile"] as? Row)?["display_name"] is NSNull)
        let lockedState = try #require((locked["access"] as? Row)?["relationship_state"] as? Row)
        #expect(lockedState["partner_account_name"] is NSNull && lockedState["partner_nickname"] is NSNull)
        #expect(!String(describing: locked).contains("p1."))
        #expect(throws: ContentProtectionError.locked) {
            _ = try Self.protect("identity:update_own_profile", ["p_display_name": "Ada"], fixture.alice)
        }

        // A plaintext name from the server is never shown on an encrypted client.
        fixture.alice.install(fixture.pair.session(for: fixture.pair.alice))
        var plain = profile
        plain["display_name"] = "Server Supplied"
        let shown = try #require(try Self.reveal("identity:ensure_current_user", plain, fixture.alice) as? Row)
        #expect(shown["display_name"] is NSNull)
        #expect(throws: ContentProtectionError.malformed) {
            _ = try Self.reveal("identity:update_own_profile", [plain], fixture.alice)
        }

        var tampered = profile
        tampered["display_name"] = personal.replacingOccurrences(of: ".profile_name.", with: ".profile_nane.")
        #expect(throws: ContentProtectionError.self) {
            _ = try Self.reveal("identity:launch", ["profile": tampered], fixture.alice)
        }
        var swapped = profile
        swapped["name_revision"] = UUID().uuidString
        #expect(throws: ContentProtectionError.self) {
            _ = try Self.reveal("identity:launch", ["profile": swapped], fixture.alice)
        }
    }

    @Test func aPartnerNameOpensOnlyForTheCurrentCoupleEpochAndAuthor() throws {
        let fixture = Fixture()
        let args = try Self.protect("identity:update_own_profile", ["p_display_name": "Ada"], fixture.alice)
        let shared = try #require(args["p_shared_display_name"] as? String)
        let revision = try #require(args["p_name_revision"] as? String)
        func name(_ state: Row, _ encryption: PaeoniaEncryption) throws -> Any? {
            let snapshot: [Row] = [["relationship_state": state]]
            let rows = try Self.reveal("access:get_access_snapshot", snapshot, encryption) as? [Row]
            return (rows?.first?["relationship_state"] as? Row)?["partner_account_name"]
        }
        #expect(try name(fixture.state(partnerName: shared, revision: revision), fixture.bob) as? String == "Ada")
        // Another couple or a different partner than the verified one shows nothing yet.
        #expect(try name(fixture.state(partnerName: shared, revision: revision, couple: UUID()), fixture.bob) is NSNull)
        let stranger = fixture.state(partnerName: shared, revision: revision, partner: UUID())
        #expect(try name(stranger, fixture.bob) is NSNull)
        #expect(try name(fixture.state(partnerName: "Ada", revision: revision), fixture.bob) is NSNull)
        // The right couple with a substituted revision or author is tampering.
        #expect(throws: ContentProtectionError.self) {
            _ = try name(fixture.state(partnerName: shared, revision: UUID().uuidString), fixture.bob)
        }
        // The owner's personal envelope is never accepted as the partner's copy.
        let personal = try #require(args["p_display_name"] as? String)
        #expect(throws: ContentProtectionError.self) {
            _ = try name(fixture.state(partnerName: personal, revision: revision), fixture.bob)
        }

        // An unpaired owner seals only the personal name.
        let solo = PaeoniaEncryption(retries: ContentRetryStore(directory: fixture.directory.appending(path: "s")))
        let session = fixture.pair.session(for: fixture.pair.alice)
        solo.install(EncryptionSession(
            identity: EncryptionIdentity(
                userID: fixture.pair.alice.id, deviceID: fixture.pair.alice.device,
                coupleID: nil, partnerID: nil, epochID: nil
            ),
            archiveID: session.archiveID, archiveKey: session.archiveKey, signingKey: session.signingKey,
            archives: session.archives, epochs: [:], signers: [fixture.pair.alice.device: fixture.pair.alice.signer]
        ))
        let unpaired = try Self.protect("identity:update_own_profile", ["p_display_name": "Ada"], solo)
        #expect(unpaired["p_shared_display_name"] == nil)
        #expect((unpaired["p_display_name"] as? String)?.hasPrefix("p1.p.") == true)
    }

    @Test func aNicknameIsPersonalToItsAuthorAndBoundToTheCouple() throws {
        let fixture = Fixture()
        let path = "partnerNickname:set_partner_nickname"
        let args = try Self.protect(path, ["p_nickname": "  Bobby  Bear "], fixture.alice)
        let sealed = try #require(args["p_nickname"] as? String)
        let revision = try #require(args["p_nickname_revision"] as? String)
        #expect(sealed.hasPrefix("p1.p.") && !sealed.contains("Bobby"))
        #expect(try fixture.alice.inspect(sealed).binding.object == fixture.pair.couple.encryptionID)

        let response: Row = ["partner_nickname": sealed, "nickname_revision": revision]
        let shown = try #require(try Self.reveal(path, response, fixture.alice) as? Row)
        #expect(shown["partner_nickname"] as? String == "Bobby Bear" && shown["nickname_revision"] == nil)
        #expect(throws: ContentProtectionError.self) { _ = try Self.reveal(path, response, fixture.bob) }
        #expect(throws: ContentProtectionError.malformed) {
            _ = try Self.reveal(path, ["partner_nickname": "Bobby", "nickname_revision": revision], fixture.alice)
        }

        let state = fixture.state(
            partnerName: NSNull(), revision: NSNull(), nickname: sealed, nicknameRevision: revision,
            partner: fixture.pair.bob.id
        )
        let snapshot: [Row] = [["relationship_state": state]]
        let rows = try #require(try Self.reveal("access:get_access_snapshot", snapshot, fixture.alice) as? [Row])
        #expect((rows.first?["relationship_state"] as? Row)?["partner_nickname"] as? String == "Bobby Bear")

        let cleared = try Self.protect(path, ["p_nickname": "   "], fixture.alice)
        #expect(cleared["p_nickname"] is NSNull && cleared["p_nickname_revision"] == nil)
        #expect(throws: ContentProtectionError.malformed) {
            _ = try Self.protect(path, ["p_nickname": String(repeating: "b", count: 31)], fixture.alice)
        }
    }

    @Test func providerNamesFollowTheOldServerCopyRules() {
        #expect(ProfileProtection.providerName("  Ada \n Lovelace  ") == "Ada Lovelace")
        #expect(ProfileProtection.providerName(String(repeating: "x", count: 90))?.unicodeScalars.count == 80)
        #expect(ProfileProtection.providerName("   ") == nil && ProfileProtection.providerName(nil) == nil)
        #expect(ProfileProtection.providerName("Ada\u{0}") == nil)
    }
}
