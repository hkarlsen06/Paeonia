import Foundation

/// The problem report calls (`backend/convex/problemReports.ts`). A send goes straight to the
/// server while the screen waits, so a failed send keeps the draft on screen with a retry.
nonisolated protocol ProblemReportGatewaying: Sendable {
    /// Newest first.
    func reports() async throws -> [ProblemReport]
    /// Uploads the screenshots, then sends the report. Retrying with the same ids sends it once.
    func send(
        reportID: UUID,
        message: String,
        screenshots: [ProblemReportScreenshot],
        diagnostics: ProblemReportDiagnostics,
        operation: SyncClientOperation
    ) async throws
    func markRepliesSeen() async throws
}

nonisolated struct LiveProblemReportGateway: ProblemReportGatewaying {
    let client: PaeoniaConvexClient

    func reports() async throws -> [ProblemReport] {
        try await client.query("problemReports:list_my_problem_reports")
    }

    func send(
        reportID: UUID,
        message: String,
        screenshots: [ProblemReportScreenshot],
        diagnostics: ProblemReportDiagnostics,
        operation: SyncClientOperation
    ) async throws {
        let generation = client.encryption.accessGeneration
        let uploader = MediaUploader(client: client)
        var assetIDs: [UUID] = []
        for screenshot in screenshots {
            guard generation == client.encryption.accessGeneration else { throw ContentProtectionError.revoked }
            let upload = MediaUpload.problemReportScreenshot(
                reportID: reportID,
                width: screenshot.photo.width,
                height: screenshot.photo.height
            )
            assetIDs.append(try await uploader.uploadDisclosedScreenshot(
                screenshot.photo.jpeg,
                as: upload,
                reserveOperation: screenshot.reserve,
                finalizeOperation: screenshot.finalize
            ))
        }
        guard generation == client.encryption.accessGeneration else { throw ContentProtectionError.revoked }
        let _: SendResponse = try await client.mutation(
            "problemReports:send_problem_report",
            args: SendRequest(
                reportID: reportID,
                message: message,
                screenshotAssetIDs: assetIDs,
                diagnostics: diagnostics,
                operation: ClientOperationFields(operation)
            )
        )
    }

    func markRepliesSeen() async throws {
        try await client.mutation("problemReports:mark_problem_report_replies_seen")
    }

    struct SendRequest: Encodable {
        let reportID: UUID
        let message: String
        let screenshotAssetIDs: [UUID]
        let diagnostics: ProblemReportDiagnostics
        let operation: ClientOperationFields

        enum CodingKeys: String, CodingKey {
            case reportID = "p_report_id"
            case message = "p_message"
            case screenshotAssetIDs = "p_screenshot_asset_ids"
            case diagnostics = "p_diagnostics"
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(reportID, forKey: .reportID)
            try container.encode(message, forKey: .message)
            try container.encode(screenshotAssetIDs, forKey: .screenshotAssetIDs)
            try container.encode(diagnostics, forKey: .diagnostics)
            try operation.encode(to: encoder)
        }
    }

    private struct SendResponse: Decodable {
        let id: UUID
    }
}

nonisolated enum ProblemReportGatewayFactory {
    static func makeDefault() -> (any ProblemReportGatewaying)? {
        (try? PaeoniaConvexClientProvider.shared.client()).map(LiveProblemReportGateway.init(client:))
    }
}
