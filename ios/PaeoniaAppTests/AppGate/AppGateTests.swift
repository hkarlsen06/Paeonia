import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct AppGateTests {
    private func status(_ json: String) throws -> AppStatus {
        try JSONDecoder().decode(AppStatus.self, from: Data(json.utf8))
    }

    private func gate(_ json: String, build: String?, norwegian: Bool = false) throws -> AppGate {
        AppGate(
            status: try status(json), build: build.flatMap(AppBuild.init), prefersNorwegian: norwegian
        )
    }

    @Test func buildsCompareOneNumberAtATime() throws {
        let older = try #require(AppBuild("20261206.934"))
        let newer = try #require(AppBuild("20261206.1934"))
        #expect(older < newer)
        #expect(try #require(AppBuild("2.0")) == #require(AppBuild("2")))
        #expect(try #require(AppBuild("1.10")) > #require(AppBuild("1.9")))
    }

    @Test func aBuildNeedsDotSeparatedNumbers() {
        for text in ["", "1..2", "1.x", "-1", "1.2-beta", " 1"] {
            #expect(AppBuild(text) == nil)
        }
    }

    @Test func anEmptyStatusIsOpen() throws {
        #expect(try gate("{}", build: "1") == .open)
        #expect(try gate(#"{"unknown": 3}"#, build: "1") == .open)
    }

    @Test func anOlderBuildMustUpdate() throws {
        let json = #"{"minimum_build": "20261206.1934"}"#
        #expect(try gate(json, build: "20261206.1910") == .update)
        #expect(try gate(json, build: "20261206.1934") == .open)
        #expect(try gate(json, build: nil) == .open)
    }

    @Test func maintenanceWinsAndSpeaksTheAppLanguage() throws {
        let json = #"{"minimum_build": "9", "maintenance": {"en": "Back soon", "nb": "Straks tilbake"}}"#
        #expect(try gate(json, build: "1") == .maintenance(message: "Back soon"))
        #expect(try gate(json, build: "1", norwegian: true) == .maintenance(message: "Straks tilbake"))
        #expect(try gate(#"{"maintenance": {"en": "Back soon"}}"#, build: "1", norwegian: true)
            == .maintenance(message: "Back soon"))
    }

    @Test func aMalformedFieldCountsAsAbsent() throws {
        let json = #"{"minimum_build": "soon", "maintenance": "yes"}"#
        #expect(try gate(json, build: "1") == .open)
        #expect(try gate(#"{"minimum_build": 5, "maintenance": {"en": "Back soon"}}"#, build: "1")
            == .maintenance(message: "Back soon"))
    }

    // MARK: - The signed status

    private static let operatorKey = Curve25519.Signing.PrivateKey()
    private static let notice = #""maintenance":{"en":"Back soon","nb":"Straks tilbake","until":2000}"#

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    /// `payload` signed the way `scripts/app-status` signs it.
    private func signed(
        _ payload: String, by key: Curve25519.Signing.PrivateKey = operatorKey,
        context: String = SignedAppStatus.context
    ) throws -> String {
        let encoded = base64URL(Data(payload.utf8))
        return "\(encoded).\(base64URL(try key.signature(for: Data((context + encoded).utf8))))"
    }

    /// What the app makes of the relay's answer `json` when the operator's key is `operatorKey`.
    private func obeyed(_ json: String) -> SignedAppStatus? {
        SignedAppStatus(response: Data(json.utf8), keys: [Self.operatorKey.publicKey])
    }

    private func gate(_ status: SignedAppStatus, at seconds: TimeInterval) -> AppGate {
        AppGate(
            status: status.status(at: Date(timeIntervalSince1970: seconds)), build: AppBuild("1"),
            prefersNorwegian: false
        )
    }

    @Test func aStatusTheOperatorSignedIsObeyedUntilItsNoticeEnds() throws {
        let payload = #"{"v":1,"issued_at":1000,"minimum_build":"9",\#(Self.notice)}"#
        let status = try #require(obeyed(#"{"signed":"\#(try signed(payload))"}"#))
        #expect(status.issuedAt == Date(timeIntervalSince1970: 1_000))
        #expect(gate(status, at: 1_999) == .maintenance(message: "Back soon"))
        // The notice has ended, and the minimum build it came with still holds.
        #expect(gate(status, at: 2_000) == .update)
    }

    @Test func aNoticeThatNamesNoEndIsNotShown() throws {
        let payload = #"{"v":1,"issued_at":1000,"maintenance":{"en":"Back soon","nb":"Straks tilbake"}}"#
        let status = try #require(obeyed(#"{"signed":"\#(try signed(payload))"}"#))
        #expect(gate(status, at: 1_000) == .open)
    }

    @Test func whatTheRelaySaysUnsignedIsNotObeyed() throws {
        let unsigned = #""minimum_build":"9","maintenance":{"en":"Pay here","nb":"Betal her"}"#
        #expect(obeyed("{\(unsigned)}") == nil)
        #expect(obeyed("{}") == nil)
        // Beside a signed status, the unsigned fields still count for nothing.
        let open = try signed(#"{"v":1,"issued_at":1000}"#)
        let status = try #require(obeyed(#"{\#(unsigned),"signed":"\#(open)"}"#))
        #expect(gate(status, at: 1_000) == .open)
    }

    @Test func onlyTheOperatorsSignatureCounts() throws {
        let payload = #"{"v":1,"issued_at":1000,\#(Self.notice)}"#
        let good = try signed(payload)
        #expect(obeyed(#"{"signed":"\#(good)"}"#) != nil)
        let other = #"{"v":1,"issued_at":1000,"maintenance":{"en":"Pay here","nb":"Betal her","until":2000}}"#
        let signature = good.split(separator: ".")[1]
        let refused = [
            try signed(payload, by: Curve25519.Signing.PrivateKey()),
            // Another text under the operator's signature.
            "\(base64URL(Data(other.utf8))).\(signature)",
            // The operator's key signing the same bytes as something other than an app status.
            try signed(payload, context: ""),
            try signed(#"{"v":2,"issued_at":1000,\#(Self.notice)}"#),
            try signed(#"{"issued_at":1000,\#(Self.notice)}"#),
            try signed(#"{"v":1,\#(Self.notice)}"#),
            "\(good).\(signature)",
            String(good.split(separator: ".")[0]),
            "\(good)=",
            "",
        ]
        for value in refused {
            #expect(obeyed(#"{"signed":"\#(value)"}"#) == nil, "\(value.prefix(40))")
        }
        #expect(obeyed(#"{"signed":7}"#) == nil)
        #expect(obeyed("not json") == nil)
    }

    @Test func aStatusOlderThanOneThePhoneObeyedIsSomeoneServingItAgain() {
        let status = SignedAppStatus(
            status: AppStatus(minimumBuild: nil, maintenance: nil), issuedAt: Date(timeIntervalSince1970: 5_000))
        let now = Date(timeIntervalSince1970: 5_000)
        #expect(status.supersedes(newestSeen: nil, now: now))
        #expect(status.supersedes(newestSeen: Date(timeIntervalSince1970: 4_999), now: now))
        #expect(status.supersedes(newestSeen: Date(timeIntervalSince1970: 5_000), now: now))
        #expect(!status.supersedes(newestSeen: Date(timeIntervalSince1970: 5_001), now: now))
        // Signed with a clock far ahead: obeying it would make the phone refuse every status after it.
        #expect(status.supersedes(newestSeen: nil, now: now.addingTimeInterval(-SignedAppStatus.clockSlack)))
        #expect(!status.supersedes(newestSeen: nil, now: now.addingTimeInterval(-SignedAppStatus.clockSlack - 1)))
    }

    /// The monitor as the app runs it, with the relay's answers and the phone's kept memory stood in.
    @MainActor
    @Test func thePhoneObeysTheNewestSignedStatusAcrossAnswersAndLaunches() async throws {
        let suite = "AppGateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var answer: Data?
        let launch = { AppGateMonitor(defaults: defaults, keys: [Self.operatorKey.publicKey]) { answer } }
        func relayAnswers(_ payload: String) throws {
            answer = Data(#"{"signed":"\#(try signed(payload))"}"#.utf8)
        }
        let now = Date(timeIntervalSince1970: 10_000)
        let until = #""maintenance":{"en":"Back soon","nb":"Straks tilbake","until":20000}"#
        let notice = #"{"v":1,"issued_at":9000,\#(until)}"#
        let monitor = launch()

        try relayAnswers(notice)
        await monitor.refresh(now: now)
        #expect(monitor.gate != .open)
        // The relay can't be reached, or answers without a signed status: the notice stays until it ends.
        answer = nil
        await monitor.refresh(now: now)
        #expect(monitor.gate != .open)
        answer = Data(#"{"maintenance":{"en":"Pay here","nb":"Betal her"}}"#.utf8)
        await monitor.refresh(now: now)
        #expect(monitor.gate != .open)
        await monitor.refresh(now: Date(timeIntervalSince1970: 20_000))
        #expect(monitor.gate == .open)

        // The operator lifts the notice, and someone serves the notice again.
        try relayAnswers(#"{"v":1,"issued_at":9500}"#)
        await monitor.refresh(now: now)
        #expect(monitor.gate == .open)
        try relayAnswers(notice)
        await monitor.refresh(now: now)
        #expect(monitor.gate == .open)
        // The phone remembers across launches which status it obeyed last.
        let relaunched = launch()
        await relaunched.refresh(now: now)
        #expect(relaunched.gate == .open)
        // A newer notice is obeyed, and what the relay says unsigned never is.
        try relayAnswers(#"{"v":1,"issued_at":9600,\#(until)}"#)
        await relaunched.refresh(now: now)
        #expect(relaunched.gate != .open)
        answer = Data(#"{"minimum_build":"99999999","maintenance":{"en":"Pay here","nb":"Betal her"}}"#.utf8)
        let fresh = launch()
        await fresh.refresh(now: now)
        #expect(fresh.gate == .open)
    }

    /// An open status that `scripts/app-status` signed with the operator's own key, so the key the app
    /// pins and the bytes the script signs are checked against each other. Serving it to a phone opens
    /// nothing that keeping every status from the phone would not.
    @Test func theKeyTheAppPinsVerifiesWhatTheScriptSigns() throws {
        let signed =
            "eyJ2IjoxLCJpc3N1ZWRfYXQiOjE3OTgwNzcyNzd9"
            + ".h83Dsio7pcZfN9B9bGhJllgzASDCCifIdhNQOz_59DCWwMSR-SPAxeHTR4DFMNKuajr5t5E7lBi1ayjSdlR_CQ"
        let answer = #"{"signed":"\#(signed)"}"#
        let status = try #require(SignedAppStatus(response: Data(answer.utf8)))
        #expect(status.issuedAt == Date(timeIntervalSince1970: 1_798_077_277))
        #expect(status.status == AppStatus(minimumBuild: nil, maintenance: nil))
    }
}
