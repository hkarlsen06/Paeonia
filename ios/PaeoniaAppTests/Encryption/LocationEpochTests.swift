import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct LocationEpochTests {
    typealias Row = [String: Any]

    private let pair = EncryptionFixture.Pair()
    private let replacement = EncryptionFixture.Member()
    private let epoch = UUID()
    private let key = SymmetricKey(size: .bits256)
    private let at = "2027-02-14T12:00:00.000Z"

    private func device(
        partner: Bool = false, trusted: Bool = true, activeKey: Bool = true
    ) -> PaeoniaEncryption {
        let me = partner ? pair.bob : replacement
        let own = VerifiedSigner(
            author: pair.alice.id, archive: replacement.archive, key: replacement.signing.publicKey
        )
        var signers = [pair.alice.device: pair.alice.signer, replacement.device: own]
        if trusted { signers[pair.bob.device] = pair.bob.signer }
        let service = PaeoniaEncryption.inMemory()
        service.install(EncryptionSession(
            identity: EncryptionIdentity(
                userID: partner ? pair.bob.id : pair.alice.id, deviceID: me.device,
                coupleID: pair.couple, partnerID: partner ? pair.alice.id : pair.bob.id, epochID: epoch
            ),
            archiveID: me.archive, archiveKey: me.key, signingKey: me.signing,
            archives: [me.archive: me.key], epochs: activeKey ? [epoch: key] : [:], signers: signers,
            hasReplacedKeys: true
        ))
        return service
    }

    private func previous(_ member: EncryptionFixture.Member) -> PaeoniaEncryption {
        let service = PaeoniaEncryption.inMemory()
        service.install(pair.session(for: member))
        return service
    }

    private func talk(_ author: PaeoniaEncryption, busy: Bool = true) throws -> Row {
        let user = try author.requireIdentity().userID
        var args: Row = [
            "p_expected_owner_id": user.uuidString, "p_expected_couple_id": pair.couple.uuidString,
            "p_busy": busy, "p_source": "manual", "p_set_at": at
        ]
        try LocationProtection.protectTalk(&args, author)
        return [
            "value": try #require(args["p_sealed_talk"] as? String), "set_at": at,
            "quiet_through": try #require(args["p_quiet_through"] as? String)
        ]
    }

    private func read(_ talk: Row, as viewer: PaeoniaEncryption, battery: Any = NSNull()) throws -> Row {
        let input: Row = [
            "user_id": pair.alice.id.uuidString, "couple_id": pair.couple.uuidString,
            "sealed_talk": NSNull(), "talk_status": ["busy": NSNull()],
            "partner": [
                "user_id": pair.bob.id.uuidString, "sealed_battery": battery, "sealed_talk": talk,
                "battery": NSNull(), "weather": NSNull(), "talk_status": ["busy": NSNull()]
            ] as Row
        ]
        let result = try LocationProtection.status(input, viewer)
        return try #require(result["partner"] as? Row)
    }

    @Test func aVerifiedPastOverrideStaysPrivateWhileNewReadingsAppear() throws {
        let prior = try talk(previous(pair.bob))
        let partner = device(partner: true)
        let reader = device()
        var report: Row = [
            "p_expected_owner_id": pair.bob.id.uuidString, "p_expected_couple_id": pair.couple.uuidString,
            "p_level": 77, "p_charging": false, "p_device": "phone", "p_reported_at": at
        ]
        try LocationProtection.protectBattery(&report, partner)
        let battery: Row = [
            "value": try #require(report["p_sealed_battery"] as? String), "device": "phone", "reported_at": at
        ]
        let mixed = try read(prior, as: reader, battery: battery)
        #expect(mixed["talk_status"] is NSNull)
        #expect(mixed["sealed_talk"] == nil)
        #expect((mixed["battery"] as? Row)?["level"] as? Int == 77)
        let different = battery.merging(["device": "pad"]) { _, next in next }
        #expect(throws: ContentProtectionError.wrongContext) { try read(prior, as: reader, battery: different) }
        let authorView: Row = [
            "user_id": pair.bob.id.uuidString, "couple_id": pair.couple.uuidString, "sealed_talk": prior
        ]
        let kept = try LocationProtection.ownTalk(authorView, partner)
        #expect(kept["source"] as? String == "manual" && kept["busy"] as? Bool == true)
        let fresh = try read(talk(partner, busy: false), as: reader)
        #expect((fresh["talk_status"] as? Row)?["busy"] as? Bool == false)
    }

    @Test func priorRecoveryNeverMasksUnverifiedOrCurrentKeyFailures() throws {
        var prior = try talk(previous(pair.bob))
        #expect(throws: ContentProtectionError.unverified) { try read(prior, as: device(trusted: false)) }
        #expect(throws: ContentProtectionError.wrongContext) { try read(talk(previous(pair.alice)), as: device()) }
        #expect(throws: ContentProtectionError.missingKey) {
            try read(talk(device(partner: true)), as: device(activeKey: false))
        }
        let own: Row = [
            "user_id": pair.alice.id.uuidString, "couple_id": pair.couple.uuidString,
            "sealed_talk": try talk(previous(pair.alice))
        ]
        #expect(throws: ContentProtectionError.missingKey) { try LocationProtection.ownTalk(own, device()) }
        let changed = prior.merging(["quiet_through": at]) { _, next in next }
        #expect(throws: ContentProtectionError.wrongContext) { try read(changed, as: device()) }
        var fields = try #require(prior["value"] as? String).components(separatedBy: ".")
        fields[13] = Data(repeating: 0, count: 64).base64EncodedString()
        prior["value"] = fields.joined(separator: ".")
        #expect(throws: ContentProtectionError.invalidSignature) { try read(prior, as: device()) }
    }

    @MainActor @Test func backgroundAnswerFromBeforeLossCannotRestoreTheOldOptIn() async {
        let state = LocationDeviceState(
            userID: UUID(), coupleID: UUID(), updatesWhileClosed: nil, permission: .always
        )
        let requests = AsyncStream<CheckedContinuation<Bool, Never>>.makeStream()
        let finished = AsyncStream<Void>.makeStream()
        let reporter = LocationDeviceStateReporter { _, _ in
            let result = await withCheckedContinuation { requests.continuation.yield($0) }
            finished.continuation.yield()
            return ReportLocationDeviceStateResponse(updatesWhileClosed: result)
        }
        var applied = [Bool]()
        reporter.currentState = { state }
        reporter.handleAnswer = { value, answer in
            applied.append(answer.updatesWhileClosed)
            return value
        }
        var replies = requests.stream.makeAsyncIterator()
        var completions = finished.stream.makeAsyncIterator()
        reporter.report()
        let old = await replies.next()
        reporter.forget()
        reporter.report()
        let fresh = await replies.next()
        old?.resume(returning: true)
        _ = await completions.next()
        fresh?.resume(returning: false)
        _ = await completions.next()
        #expect(applied == [false])
    }
}
