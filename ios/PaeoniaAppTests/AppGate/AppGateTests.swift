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
}
