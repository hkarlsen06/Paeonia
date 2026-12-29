import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ProblemReportTests {
    @Test func visibleDetailsMatchEveryFieldInTheFrozenRequestEvenAfterARetry() async throws {
        let gateway = ProblemReportRecorder()
        let model = ProblemReportViewModel(gateway: gateway, operations: ReportOperations())
        model.draft = "  Something froze  "
        await model.send()
        #expect(await gateway.attempts.isEmpty)
        #expect(!model.canSend)
        let preview = snapshot(voiceOver: true)
        await model.prepareDiagnostics { preview }
        #expect(model.canSend)
        await model.send()
        guard case .sendFailed = model.event else {
            Issue.record("An interrupted send must preserve the report and its preview.")
            return
        }
        #expect(model.draft == "  Something froze  ")
        await model.prepareDiagnostics { snapshot(voiceOver: false) }
        #expect(model.diagnostics == preview)
        let displayed = try #require(model.diagnostics).details
        await model.send()
        let attempts = await gateway.attempts
        try #require(attempts.count == 2)
        #expect(attempts[0].operation == attempts[1].operation)
        #expect(attempts[0].reportID == attempts[1].reportID)
        for attempt in attempts {
            #expect(attempt.message == "Something froze")
            try verify(displayed, against: attempt)
        }
        #expect(model.event == .sent)
        #expect(model.diagnostics == nil)
        #expect(model.reportID != attempts[0].reportID)
        await model.prepareDiagnostics { snapshot(voiceOver: false) }
        #expect(model.diagnostics?.voiceOver == false)
    }

    @Test func aReportChangedAfterALostAnswerGoesOutAsANewOne() async throws {
        let gateway = ProblemReportRecorder()
        let model = ProblemReportViewModel(gateway: gateway, operations: ReportOperations())
        model.draft = "Something froze"
        await model.prepareDiagnostics { snapshot(voiceOver: false) }
        await model.send()
        model.draft = "Something froze again"
        await model.send()
        let attempts = await gateway.attempts
        try #require(attempts.count == 2)
        #expect(attempts[0].reportID != attempts[1].reportID)
        #expect(attempts[0].operation != attempts[1].operation)
        #expect(model.event == .sent)
    }

    @Test func preparingOrRemovingAScreenshotDoesNotSendItAndFailureKeepsTheCleanPreview() async throws {
        let gateway = ProblemReportRecorder()
        let model = ProblemReportViewModel(gateway: gateway, operations: ReportOperations())
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAACXBIWXMAAAABAAAAAQBPJcTWAAAAFElEQVR4" +
            "nGNkYPjLgA2wYBUdtBIAzzEBGxVmohQAAAAASUVORK5CYII="
        ))
        model.draft = "Picture"
        await model.prepareDiagnostics { snapshot(voiceOver: true) }
        await model.addScreenshots([Data([0, 1])])
        #expect(model.event == .screenshotUnreadable)
        #expect(model.screenshots.isEmpty)
        await model.addScreenshots([png]) { data in
            #expect(!model.canSend)
            await model.send()
            return data
        }
        let removed = try #require(model.screenshots.first)
        model.removeScreenshot(removed.id)
        await model.addScreenshots([png])
        let selected = try #require(model.screenshots.first)
        #expect(selected.photo.jpeg != png)
        #expect(selected.photo.jpeg.starts(with: [0xff, 0xd8]))
        #expect(await gateway.attempts.isEmpty)
        await model.send()
        #expect(model.previews[selected.id] != nil)
        #expect(model.screenshots.first?.id == selected.id)
        await model.send()
        let attempts = await gateway.attempts
        #expect(attempts.count == 2)
        for attempt in attempts {
            #expect(attempt.screenshots.map(\.id) == [selected.id])
            #expect(attempt.screenshots.first?.photo.jpeg == selected.photo.jpeg)
            #expect(attempt.screenshots.first?.reserve == selected.reserve)
        }
        #expect(model.screenshots.isEmpty && model.previews.isEmpty)
    }

    @Test func anotherAccountOrCoupleGetsAnEmptyReport() {
        let me = UUID()
        let couple = UUID()
        for (user, otherCouple) in [(UUID(), couple), (me, UUID())] {
            let keeper = ProblemReportKeeper()
            keeper.report(userID: me, coupleID: couple).draft = "Something froze"
            #expect(keeper.report(userID: me, coupleID: couple).draft == "Something froze")
            #expect(keeper.report(userID: user, coupleID: otherCouple).draft.isEmpty)
            #expect(keeper.report(userID: me, coupleID: couple).draft.isEmpty)
        }
    }

    private func verify(
        _ visible: [ProblemReportDiagnostics.Detail], against attempt: ProblemReportRecorder.Attempt
    ) throws {
        let request = LiveProblemReportGateway.SendRequest(
            reportID: attempt.reportID, message: attempt.message, screenshotAssetIDs: [],
            diagnostics: attempt.diagnostics, operation: ClientOperationFields(attempt.operation)
        )
        let data = try JSONEncoder().encode(request)
        let args = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fields = try #require(args["p_diagnostics"] as? [String: Any])
        #expect(Set(visible.map(\.id.rawValue)) == Set(fields.keys))
        #expect(visible.count == fields.count)
        for detail in visible {
            let field = fields[detail.id.rawValue]
            switch detail.value {
            case let .text(text), let .setting(text), let .size(text):
                #expect(field as? String == text)
            case let .flag(enabled):
                #expect(field as? Bool == enabled)
            }
        }
    }

    private func snapshot(voiceOver: Bool) -> ProblemReportDiagnostics {
        .init(
            appVersion: "1.2", appBuild: "123", osVersion: "27", deviceModel: "Phone",
            appLanguage: "nb", locale: "nb_NO", timeZone: "Europe/Oslo", textSize: "accessibility3",
            appearance: .dark, voiceOver: voiceOver, reduceMotion: false, lowPowerMode: true,
            notifications: "allowed", notificationsAlert: "enabled", notificationsAlertStyle: "banner",
            notificationsLockScreen: "disabled", notificationsCenter: "enabled", notificationsSound: "disabled",
            notificationsBadge: "enabled", notificationsScheduledDelivery: "not_supported",
            notificationsTimeSensitive: "disabled", notificationsShowPreviews: "when_authenticated"
        )
    }
}

private actor ProblemReportRecorder {
    struct Attempt: Sendable {
        let reportID: UUID
        let message: String
        let screenshots: [ProblemReportScreenshot]
        let diagnostics: ProblemReportDiagnostics
        let operation: SyncClientOperation
    }

    private(set) var attempts: [Attempt] = []

    func reports() -> [ProblemReport] { [] }
    func markRepliesSeen() {}

    func send(
        reportID: UUID, message: String, screenshots: [ProblemReportScreenshot],
        diagnostics: ProblemReportDiagnostics, operation: SyncClientOperation
    ) throws {
        attempts.append(.init(
            reportID: reportID, message: message, screenshots: screenshots,
            diagnostics: diagnostics, operation: operation
        ))
        if attempts.count == 1 { throw URLError(.networkConnectionLost) }
    }
}

extension ProblemReportRecorder: ProblemReportGatewaying {}

@MainActor
private final class ReportOperations: SyncClientOperationProviding {
    private let clientID = UUID()
    private var sequence: Int64 = 0

    func makeOperation() -> SyncClientOperation {
        sequence += 1
        return SyncClientOperation(clientID: clientID, clientSequence: sequence)
    }
}
