import Foundation

/// Only the app can open and publish encrypted media. A widget refresh checks
/// whether it may still show the previews the app last published.
enum PaeoniaWidgetRefreshService {
    static let appGroupIdentifier = "group.no.paeonia.app"

    private struct StatusRequest: Encodable {
        let proof: String
        enum CodingKeys: String, CodingKey { case proof = "p_proof" }
    }

    @MainActor private static var inFlight: Task<Void, Error>?

    /// Runs one refresh at a time. A caller that arrives while a refresh is
    /// running waits for that refresh instead of starting a second fetch.
    @MainActor
    static func refresh() async throws {
        let task: Task<Void, Error>
        if let inFlight {
            task = inFlight
        } else {
            task = Task { @MainActor in
                defer { inFlight = nil }
                try await performRefresh()
            }
            inFlight = task
        }
        // Waiting on a task ignores cancellation, so pass it on. A caller that
        // gives up (the timeline deadline) then stops the shared fetch quickly.
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @MainActor
    private static func performRefresh() async throws {
        guard PaeoniaClerk.publishableKey() != nil else {
            throw RefreshError.missingConfiguration
        }
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw RefreshError.unavailableAppGroup
        }
        guard let approval = try? WidgetProjectionApproval.read(in: container) else { return }
        guard let signIn = try await PaeoniaClerk.signInForRefresh() else {
            try approval.signedOut(in: container)
            throw RefreshError.notSignedIn
        }
        let epoch = WidgetRefreshEpoch(signIn: signIn)
        let client = try PaeoniaConvexClientProvider.shared.client()
        try await WidgetProjectionApproval.refresh(
            in: container, defaults: UserDefaults(suiteName: appGroupIdentifier),
            current: { epoch.isCurrent }
        ) { proof in
            try await client.query(WidgetProjectionApproval.route, args: StatusRequest(proof: proof))
        }
    }
}
