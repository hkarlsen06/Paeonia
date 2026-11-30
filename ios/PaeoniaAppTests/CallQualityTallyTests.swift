import Foundation
import Testing
@testable import PaeoniaApp

struct CallQualityTallyTests {
    /// Two samples 2 seconds apart in which `roles` sent, as `CallStatsLog` reads them.
    private func encodedReport(
        sending roles: [CallVideoRole],
        receiving received: [CallVideoRole] = []
    ) throws -> [String: Any] {
        var tally = CallQualityTally()
        for step in 0...5 {
            var sample = CallStatsSample(seconds: Double(step) * 2)
            for role in roles {
                sample.video[role].sent.bytesSent = step * 20_000
                sample.video[role].framesEncoded = step * 60
                sample.video[role].frameWidth = 1_080
                sample.video[role].frameHeight = 1_080
            }
            for role in received {
                sample.partnerVideo[role].bytesReceived = step * 20_000
                sample.partnerVideo[role].framesDecoded = step * 60
            }
            sample.videoReceived.bytesReceived = received.isEmpty ? 0 : step * 20_000
            tally.add(sample, thermalState: .nominal)
        }
        let report = tally.report(endReason: .hungUp, appBuild: "1", at: .now)
        let data = try JSONEncoder().encode(report)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func roles(_ report: [String: Any], _ field: String) -> Set<String> {
        Set((report[field] as? [String: Any] ?? [:]).keys)
    }

    @Test func aCameraOnTheSecondLaneIsCountedUnderItsOwnRole() throws {
        let report = try encodedReport(sending: [.camera(.second)])
        #expect(roles(report, "video_sent") == ["second_camera"])
        let second = try #require((report["video_sent"] as? [String: Any])?["second_camera"] as? [String: Any])
        #expect(second["seconds"] as? Double == 10)
        #expect(second["fps"] as? Double == 30)
        #expect(second["width"] as? Int == 1_080)
    }

    @Test func bothCamerasAndTheScreenAreThreeSeparateRecords() throws {
        let report = try encodedReport(sending: [.camera(.first), .camera(.second), .screen])
        #expect(roles(report, "video_sent") == ["first_camera", "second_camera", "screen"])
    }

    @Test func theCallsFieldsLeaveOutAStreamThatNeverRan() throws {
        let report = try encodedReport(sending: [])
        #expect(report["video_sent"] == nil)
        #expect(report["video_received"] == nil)
    }

    @Test func eachOfThePartnersStreamsIsCountedUnderItsRole() throws {
        let report = try encodedReport(sending: [], receiving: [.camera(.first), .camera(.second)])
        #expect(roles(report, "video_received") == ["first_camera", "second_camera"])
        #expect(report["video_received_seconds"] as? Double == 10)
    }
}
