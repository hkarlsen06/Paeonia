import Foundation

/// A plan as the editor saves it: a time on this phone's clock, on a weekday every week.
nonisolated struct CallPlanDraft: Equatable, Sendable {
    var title: String
    /// 0 for Sunday to 6 for Saturday.
    var weekday: Int
    var hour: Int
    var minute: Int
}

/// The `callPlans:*` functions (`backend/convex/callPlans.ts`).
nonisolated protocol CallPlansGateway: Sendable {
    /// Every reading of the couple's plans. Nil while the subscription is down.
    func readings() -> AsyncStream<CallPlansReading?>
    func save(_ draft: CallPlanDraft, id: UUID, timeZone: TimeZone) async throws
    /// Skips one time, named by its instant.
    func skip(_ id: UUID, occurrence: Date) async throws
    func delete(_ id: UUID) async throws
}

nonisolated struct LiveCallPlansGateway: CallPlansGateway {
    func readings() -> AsyncStream<CallPlansReading?> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
                for await result in live.subscribe("callPlans:get_call_plans", as: CallPlansReading.self) {
                    switch result {
                    case let .value(reading): continuation.yield(reading)
                    case .failure: continuation.yield(nil)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func save(_ draft: CallPlanDraft, id: UUID, timeZone: TimeZone) async throws {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        try await client().mutation("callPlans:save_call_plan", args: SaveRequest(
            planID: id.uuidString.lowercased(), title: title.isEmpty ? nil : title, repeats: "weekly",
            localTime: String(format: "%02d:%02d", draft.hour, draft.minute), timeZoneID: timeZone.identifier,
            weekday: draft.weekday))
    }

    func skip(_ id: UUID, occurrence: Date) async throws {
        try await client().mutation("callPlans:skip_call_plan", args: SkipRequest(
            planID: id.uuidString.lowercased(), occursAt: occurrence.formatted(.iso8601)))
    }

    func delete(_ id: UUID) async throws {
        try await client().mutation(
            "callPlans:delete_call_plan", args: DeleteRequest(planID: id.uuidString.lowercased()))
    }

    private func client() throws -> PaeoniaConvexClient {
        try PaeoniaConvexClientProvider.shared.client()
    }
}

nonisolated private struct SaveRequest: Encodable {
    let planID: String
    let title: String?
    let repeats: String
    let localTime: String
    let timeZoneID: String
    let weekday: Int

    enum CodingKeys: String, CodingKey {
        case planID = "p_plan_id"
        case title = "p_title"
        case repeats = "p_repeat"
        case localTime = "p_local_time"
        case timeZoneID = "p_time_zone_id"
        case weekday = "p_weekday"
    }
}

nonisolated private struct SkipRequest: Encodable {
    let planID: String
    let occursAt: String

    enum CodingKeys: String, CodingKey {
        case planID = "p_plan_id"
        case occursAt = "p_occurs_at"
    }
}

nonisolated private struct DeleteRequest: Encodable {
    let planID: String

    enum CodingKeys: String, CodingKey {
        case planID = "p_plan_id"
    }
}
