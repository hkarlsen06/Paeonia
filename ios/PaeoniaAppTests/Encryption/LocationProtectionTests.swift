import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct LocationProtectionTests {
    private typealias Row = [String: Any]
    private let save = "location:update_latest_partner_location"
    private let visibility = "location:get_partner_location_visibility"
    private let date = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private func addOwner(to arguments: inout Row, using encryption: PaeoniaEncryption) throws {
        let me = try encryption.requireIdentity()
        arguments["p_expected_owner_id"] = me.userID.uuidString
        arguments["p_expected_couple_id"] = try #require(me.coupleID).uuidString
    }

    private func fix(
        _ owner: PaeoniaEncryption, latitude: Double = 59.9, accuracy: Double? = 7.25,
        at: Date = .now, operation: UUID = UUID()
    ) throws -> Row {
        let identity = try owner.requireIdentity()
        let couple = try #require(identity.coupleID)
        var args: Row = [
            "p_expected_owner_id": identity.userID.uuidString, "p_expected_couple_id": couple.uuidString,
            "p_latitude": latitude, "p_longitude": 10.757933, "p_accuracy_m": accuracy as Any? ?? NSNull(),
            "p_client_operation_id": operation.uuidString, "p_couple_id": couple.uuidString,
            "p_captured_at": at.formatted(date)
        ]
        try LocationProtection.protect(path: save, arguments: &args, encryption: owner)
        let bytes = try JSONSerialization.data(withJSONObject: args)
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(!text.contains("latitude") && !text.contains("accuracy") && !text.contains("10.757933"))
        return [
            "couple_id": couple.uuidString, "user_id": identity.userID.uuidString, "captured_at": at.formatted(date),
            "client_operation_id": operation.uuidString, "sealed_fix": try #require(args["p_sealed_fix"] as? String)
        ]
    }

    private func visible(_ position: Row, _ viewer: PaeoniaEncryption) throws -> Row {
        let identity = try viewer.requireIdentity()
        return [
            "couple_id": try #require(identity.coupleID).uuidString, "viewer_user_id": identity.userID.uuidString,
            "partner_user_id": try #require(identity.partnerID).uuidString, "visibility_state": "visible",
            "partner_sharing_enabled": true, "viewer_sharing_enabled": true,
            "partner_location_fix": position, "partner_location_captured_at": try #require(position["captured_at"])
        ]
    }

    private func open(_ path: String, _ value: Any, as viewer: PaeoniaEncryption) throws -> Any {
        var result = value
        try LocationProtection.reveal(path: path, value: &result, encryption: viewer)
        return result
    }

    @Test func onlyTheIntendedPartnerCanOpenTheSignedMapAndWeatherFix() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let operation = UUID()
        let now = Date()
        let position = try fix(alice, latitude: 59.911491, at: now, operation: operation)
        let retry = try fix(alice, latitude: 59.911491, at: now, operation: operation)
        #expect(position["sealed_fix"] as? String == retry["sealed_fix"] as? String)
        #expect(throws: ContentProtectionError.conflictingRevision) {
            try fix(alice, latitude: 60, at: now, operation: operation)
        }
        let row = try visible(position, bob)
        let map = try #require(open(visibility, [row], as: bob) as? [Row])
        #expect(map.first?["partner_location_latitude"] as? Double == 59.911491)
        #expect(map.first?["partner_location_longitude"] as? Double == 10.757933)
        let weather = try #require(open("memberStatus:weather_position", position, as: bob) as? Row)
        #expect(weather["latitude"] as? Double == 59.91)
        #expect(weather["longitude"] as? Double == 10.76)
        let stranger = try EncryptionFixture.makePair().alice
        #expect(throws: (any Error).self) { try open(visibility, [row], as: stranger) }
        #expect(throws: (any Error).self) { try open(visibility, [row], as: alice) }
        bob.lock()
        #expect(throws: ContentProtectionError.locked) { try open(visibility, [row], as: bob) }
    }

    @Test func rejectsChangedTimestampRevisionSignaturePlaintextAndDisabledSharing() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let original = try fix(alice)
        let wire = try #require(original["sealed_fix"] as? String)
        for (field, value) in [
            ("sealed_fix", String(wire.dropLast(8)) + "AAAAAA=="),
            ("captured_at", Date.distantPast.formatted(date)),
            ("client_operation_id", UUID().uuidString)
        ] {
            var changed = original
            changed[field] = value
            let row = try visible(changed, bob)
            #expect(throws: (any Error).self) { try open(visibility, [row], as: bob) }
        }
        for field in ["partner_sharing_enabled", "viewer_sharing_enabled"] {
            var row = try visible(original, bob)
            row[field] = false
            #expect(throws: (any Error).self) { try open(visibility, [row], as: bob) }
        }
        var clear = try visible(original, bob)
        clear["partner_location_latitude"] = 59.911491
        #expect(throws: (any Error).self) { try open(visibility, [clear], as: bob) }
        clear.removeValue(forKey: "partner_location_fix")
        #expect(throws: (any Error).self) { try open(visibility, [clear], as: bob) }
        #expect(throws: (any Error).self) { try fix(alice, latitude: 91) }
        #expect(throws: (any Error).self) { try fix(alice, accuracy: -1) }
    }

    @Test func authorChecksBothFreshAccurateFixesBeforeSigningAMeeting() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let mine = try fix(alice)
        let nearby = try fix(bob, latitude: 59.908988, accuracy: 500)
        func confirms(_ own: Row, _ partner: Row) throws -> Bool {
            var request = own
            request["meeting_partner"] = partner
            request["meeting_confirmation"] = ["p_assertion": "forged"]
            let response = try #require(open(save, [request], as: alice) as? [Row])
            let positions = ["author": own, "partner": partner]
            let options = try #require(open("location:get_meeting_positions", positions, as: alice) as? Row)
            let proof = response.first?["meeting_confirmation"] as? Row
            #expect((options["together_now"] as? Bool) == (proof != nil))
            if let proof {
                let assertion = try #require(proof["p_assertion"] as? String)
                let header = try alice.inspect(assertion)
                let mine = try #require(own["sealed_fix"] as? String)
                let wire = try mine + "\n" + #require(partner["sealed_fix"] as? String)
                let hash = SHA256.hash(data: Data(wire.utf8)).map { String(format: "%02x", $0) }.joined()
                let time = try LocationProtection.milliseconds(proof["p_confirmed_at"])
                #expect(header.binding.kind == "location_meeting")
                #expect(header.binding.revision == "\(hash):\(time)")
                let signer = try alice.requireIdentity()
                #expect(header.device == signer.deviceID)
                let data = try alice.open(assertion, for: header.binding, author: signer.userID)
                #expect(data.isEmpty)
            }
            return proof != nil
        }
        #expect(try confirms(mine, nearby))
        #expect(try !confirms(mine, fix(bob, latitude: 59.908994)))
        #expect(try !confirms(mine, fix(bob, accuracy: 501)))
        #expect(try !confirms(mine, fix(bob, accuracy: nil)))
        #expect(try !confirms(mine, fix(bob, at: Date().addingTimeInterval(-43_201))))
        #expect(try !confirms(fix(alice, at: Date().addingTimeInterval(-3_601)), nearby))
        #expect(throws: (any Error).self) { try confirms(nearby, mine) }
    }
}

extension LocationProtectionTests {
    @Test func statusContentsSurviveWireRoundTripWithoutPlaintextOrUnverifiedStatus() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let at = Date().formatted(date)
        let owner = try alice.requireIdentity()
        let viewer = try bob.requireIdentity()
        let battery = try batteryRow(alice, at: at)
        let talk = try talkRow(alice, at: at, until: nil)
        let response: Row = [
            "couple_id": try #require(viewer.coupleID).uuidString, "user_id": viewer.userID.uuidString,
            "sealed_talk": NSNull(), "talk_status": ["busy": NSNull()],
            "partner": [
                "user_id": owner.userID.uuidString, "sealed_battery": battery, "sealed_talk": talk,
                "battery": NSNull(), "weather": NSNull(), "talk_status": ["busy": NSNull()]
            ] as Row
        ]
        let path = "memberStatus:get_partner_status"
        let clear = try #require(open(path, response, as: bob) as? Row)
        let partner = try #require(clear["partner"] as? Row)
        let reading = try #require(partner["battery"] as? Row)
        #expect(reading["level"] as? Int == 47 && reading["charging"] as? Bool == true)
        let status = try #require(partner["talk_status"] as? Row)
        #expect(status["busy"] as? Bool == true && status["source"] as? String == "focus")
        var forged = response
        for (field, value) in [("battery", reading), ("weather", ["temperature_c": 12]), ("talk_status", status)] {
            var altered = try #require(response["partner"] as? Row)
            altered[field] = value
            forged["partner"] = altered
            #expect(throws: (any Error).self) { try open(path, forged, as: bob) }
        }
        var altered = try #require(response["partner"] as? Row)
        altered["sealed_battery"] = battery.merging(["device": "pad"]) { _, next in next }
        forged["partner"] = altered
        #expect(throws: (any Error).self) { try open(path, forged, as: bob) }
    }

    private func batteryRow(_ user: PaeoniaEncryption, at: String) throws -> Row {
        var args: Row = ["p_level": 47, "p_charging": true, "p_reported_at": at, "p_device": "phone"]
        try addOwner(to: &args, using: user)
        try LocationProtection.protect(path: "memberStatus:report_battery", arguments: &args, encryption: user)
        #expect(args["p_charging"] == nil && args["p_level"] == nil)
        let value = try #require(args["p_sealed_battery"] as? String)
        return ["value": value, "device": "phone", "reported_at": at]
    }

    private func talkRow(_ user: PaeoniaEncryption, at: String, until: String?, busy: Bool = true) throws -> Row {
        var args: Row = [
            "p_busy": busy, "p_source": "focus", "p_set_at": at, "p_until": until as Any? ?? NSNull()
        ]
        try addOwner(to: &args, using: user)
        try LocationProtection.protect(path: "memberStatus:set_talk_status", arguments: &args, encryption: user)
        #expect(args["p_busy"] == nil && args["p_source"] == nil && args["p_until"] == nil)
        return [
            "value": try #require(args["p_sealed_talk"] as? String),
            "set_at": at, "quiet_through": try #require(args["p_quiet_through"] as? String)
        ]
    }

    @Test func talkScheduleIsAuthenticatedAndRetriesReuseCiphertext() throws {
        let alice = try EncryptionFixture.makePair().alice
        let me = try alice.requireIdentity()
        let at = Date().formatted(date)
        let end = Date().addingTimeInterval(3_600).formatted(date)
        let talk = try talkRow(alice, at: at, until: end)
        let retry = try talkRow(alice, at: at, until: end)
        #expect(talk["value"] as? String == retry["value"] as? String)
        let path = "memberStatus:set_talk_status"
        var reply: Row = [
            "user_id": me.userID.uuidString, "couple_id": try #require(me.coupleID).uuidString, "sealed_talk": talk
        ]
        let current = try #require(open(path, reply, as: alice) as? Row)
        #expect(current["busy_until"] as? String == end)
        reply["sealed_talk"] = talk.merging(["quiet_through": at]) { _, next in next }
        #expect(throws: (any Error).self) { try open(path, reply, as: alice) }
        let free = try talkRow(alice, at: at, until: nil, busy: false)
        reply["sealed_talk"] = free
        let cleared = try #require(open(path, reply, as: alice) as? Row)
        #expect(cleared["busy"] as? Bool == false)
        let timedPayload = try ContentCipher(#require(talk["value"] as? String)).payload
        let freePayload = try ContentCipher(#require(free["value"] as? String)).payload
        #expect(timedPayload.count == freePayload.count)
    }

    @Test func replacingAndForgettingAFixLeavesNoLocalRetryHistory() throws {
        let pair = EncryptionFixture.Pair()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let author = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        author.install(pair.session(for: pair.alice))
        let first = try fix(author)
        let second = try fix(author, latitude: 60.5)
        let folder = directory.appending(path: pair.alice.id.encryptionID)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let bytes = try Data(contentsOf: #require(files.first))
        let entry = try #require(JSONSerialization.jsonObject(with: bytes) as? Row)
        #expect(entry["wire"] as? String == second["sealed_fix"] as? String)
        #expect(entry["wire"] as? String != first["sealed_fix"] as? String)
        try author.forgetLatest("location_fix", object: pair.alice.id.encryptionID)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

extension LocationProtectionTests {
    @Test func onlyAnApprovedDeviceCanEnableSharingAndApprovalsAreActionSpecific() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let me = try alice.requireIdentity()
        let operation = UUID()
        let device = UUID()
        let clock = "2027-01-04T12:00:00.123Z"
        let previous = "2027-01-04T12:00:00.001Z"
        let fields = [
            operation.encryptionID, device.encryptionID, "23", "1799064000123", "1799064000001", "-",
            "settings_toggle", "location-sharing-v4"
        ]
        var args: Row = [
            "p_is_enabled": true, "p_couple_id": try #require(me.coupleID).uuidString, "p_local_created_at": clock,
            "p_client_operation_id": operation.uuidString, "p_client_id": device.uuidString, "p_client_sequence": 23,
            "p_source": "settings_toggle", "p_consent_version": "location-sharing-v4", "p_expected_choice_at": previous
        ]
        let path = "location:update_location_sharing_preference"
        try addOwner(to: &args, using: alice)
        try LocationProtection.protect(path: path, arguments: &args, encryption: alice)
        let proof = try #require(args["p_approval"] as? String)
        let revision = SHA256.hash(data: Data(fields.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
        let binding = ContentBinding("location_consent", object: me.userID.encryptionID, revision: revision)
        #expect(try bob.open(proof, for: binding, author: me.userID).isEmpty)
        let other = ContentBinding("location_background", object: me.userID.encryptionID, revision: revision)
        #expect(throws: (any Error).self) { try bob.open(proof, for: other, author: me.userID) }
        try addOwner(to: &args, using: alice)
        args["p_couple_id"] = UUID().uuidString
        #expect(throws: ContentProtectionError.wrongContext) {
            try LocationProtection.protect(path: path, arguments: &args, encryption: alice)
        }
    }

    @Test func lockedArchivesCanRevokeButCannotGrantLocationBackgroundOrBatterySharing() throws {
        let alice = try EncryptionFixture.makePair().alice
        let me = try alice.requireIdentity()
        let couple = try #require(me.coupleID).uuidString
        let clock = Date().formatted(date)
        let choices = [
            ("location:update_location_sharing_preference", "p_is_enabled", "location_consent"),
            ("location:report_location_device_state", "p_updates_while_closed", "location_background"),
            ("memberStatus:set_shares_battery", "p_shares", "member_battery_consent")
        ]
        var args: Row = [
            "p_couple_id": couple, "p_reported_at": clock, "p_permission": "always", "p_choice_at": clock,
            "p_client_operation_id": UUID().uuidString, "p_client_id": UUID().uuidString, "p_client_sequence": 23,
            "p_local_created_at": clock, "p_source": "settings_toggle", "p_consent_version": "location-sharing-v4"
        ]
        for (path, field, kind) in choices {
            #expect(LocationProtection.handles(path))
            var grant = args
            try addOwner(to: &grant, using: alice)
            grant[field] = true
            try LocationProtection.protect(path: path, arguments: &grant, encryption: alice)
            let proof = try #require(grant["p_approval"] as? String)
            #expect(try alice.inspect(proof).binding.kind == kind)
        }
        alice.lock()
        for (path, field, _) in choices {
            args[field] = false
            try LocationProtection.protect(path: path, arguments: &args, encryption: alice)
            #expect(args["p_approval"] == nil)
            args[field] = true
            #expect(throws: ContentProtectionError.locked) {
                try LocationProtection.protect(path: path, arguments: &args, encryption: alice)
            }
        }
    }
}

extension LocationProtectionTests {
    @Test func aTokenRefreshCannotReassignAQueuedLocationToTheOtherPerson() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let coupleID = try #require(alice.requireIdentity().coupleID)
        var args: Row = [
            "p_client_operation_id": UUID().uuidString, "p_couple_id": coupleID.uuidString,
            "p_latitude": 59.9, "p_longitude": 10.76, "p_captured_at": Date().formatted(date)
        ]
        try addOwner(to: &args, using: alice)
        #expect(throws: ContentProtectionError.wrongContext) {
            try LocationProtection.protect(path: save, arguments: &args, encryption: bob)
        }
        try addOwner(to: &args, using: alice)
        args["p_expected_couple_id"] = UUID().uuidString
        #expect(throws: ContentProtectionError.wrongContext) {
            try LocationProtection.protect(path: save, arguments: &args, encryption: alice)
        }
        try addOwner(to: &args, using: alice)
        try LocationProtection.protect(path: save, arguments: &args, encryption: alice)
        #expect(args["p_expected_owner_id"] == nil && args["p_expected_couple_id"] == nil)
    }
}

extension LocationProtectionTests {
    @Test func localAccountBindingSurvivesEncodingAndIsRemovedBeforeTransport() throws {
        let alice = try EncryptionFixture.makePair().alice
        let identity = try alice.requireIdentity()
        let request = LocationWrite(["p_is_enabled": false], identity: identity)
        let json = try JSONEncoder().encode(request)
        var fields = try #require(JSONSerialization.jsonObject(with: json) as? Row)
        #expect(fields["p_is_enabled"] as? Bool == false)
        #expect(try LocationProtection.expectedIdentity(&fields, alice) == identity)
        #expect(Set(fields.keys) == ["p_is_enabled"])
        let revoked = LocationWrite(["p_is_enabled": false], identity: nil)
        let body = try JSONEncoder().encode(revoked)
        #expect(try JSONDecoder().decode([String: Bool].self, from: body) == ["p_is_enabled": false])
    }
}
