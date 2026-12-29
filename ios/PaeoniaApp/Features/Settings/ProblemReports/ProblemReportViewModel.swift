import Foundation
import Observation
import UIKit

/// Report a problem: a draft with optional screenshots, and the reports this person sent with
/// the developer's status and reply. `ProblemReportKeeper` owns it, so a draft stays when the You page closes.
@Observable
final class ProblemReportViewModel {
    static let maxScreenshots = 4
    /// The server's limit (`MAX_PROBLEM_REPORT_LENGTH` in `backend/convex/lib/problemReports.ts`).
    static let maxMessageLength = 4_000

    enum Event: Equatable {
        case sent
        case sendFailed(PaeoniaFailure)
        /// A picked file could not be read as a picture.
        case screenshotUnreadable
    }

    var draft = ""
    private(set) var screenshots: [ProblemReportScreenshot] = []
    /// The previews, by screenshot id.
    private(set) var previews: [UUID: UIImage] = [:]
    private(set) var isPreparingScreenshots = false
    private(set) var isSending = false
    /// Nil until the first read answered.
    private(set) var reports: [ProblemReport]?
    private(set) var loadFailure: PaeoniaFailure?
    /// Reports whose reply was new when this visit read them, so the screen can mark them.
    private(set) var newReplyIDs = Set<UUID>()
    private(set) var event: Event?

    /// The report id the screenshots upload under. It stays until a send succeeds.
    private(set) var reportID = UUID()
    private(set) var diagnostics: ProblemReportDiagnostics?
    /// The send operation and what it sent, so a retry of the same draft sends it once.
    private var pendingSend: (content: [String], operation: SyncClientOperation)?

    private let gateway: (any ProblemReportGatewaying)?
    private let operations: any SyncClientOperationProviding

    init(
        gateway: (any ProblemReportGatewaying)? = ProblemReportGatewayFactory.makeDefault(),
        operations: any SyncClientOperationProviding = SyncClientOperationFactory.shared
    ) {
        self.gateway = gateway
        self.operations = operations
    }

    var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSend: Bool {
        diagnostics != nil && !trimmedDraft.isEmpty && !isSending && !isPreparingScreenshots && gateway != nil
    }

    var screenshotsLeft: Int { Self.maxScreenshots - screenshots.count }

    /// Keep the preview fixed for this draft, even if a setting changes before a retry.
    func prepareDiagnostics(_ capture: @MainActor () async -> ProblemReportDiagnostics) async {
        guard diagnostics == nil else { return }
        let report = reportID
        let snapshot = await capture()
        guard !Task.isCancelled, report == reportID, diagnostics == nil else { return }
        diagnostics = snapshot
    }

    /// The person left the screen, so its new replies are no longer new. A draft keeps its preview,
    /// and without one the next visit captures a fresh one.
    func leave() {
        newReplyIDs = []
        let hasDraft = !trimmedDraft.isEmpty || !screenshots.isEmpty || isPreparingScreenshots
        if !hasDraft { diagnostics = nil }
    }

    /// Reads the reports, and marks new replies as seen, which clears the badge on the You tab.
    func load() async {
        guard let gateway else { return }
        do {
            let fresh = try await gateway.reports()
            reports = fresh
            loadFailure = nil
            let unseen = fresh.filter { $0.reply != nil && !$0.replySeen }.map(\.id)
            guard !unseen.isEmpty else { return }
            newReplyIDs.formUnion(unseen)
            try? await gateway.markRepliesSeen()
        } catch {
            if reports == nil, !error.isCancellation { loadFailure = PaeoniaFailure(error) }
        }
    }

    /// Prepares picked pictures as clean JPEGs, up to `maxScreenshots` in all.
    func addScreenshots(_ files: [Data]) async {
        await addScreenshots(files) { $0 }
    }

    /// The picker may need to fetch the original first. Keep Send unavailable
    /// through that wait and finish preparing one image before loading the next.
    func addScreenshots<Item>(_ items: [Item], read: @MainActor (Item) async -> Data?) async {
        guard !isPreparingScreenshots, !isSending else { return }
        isPreparingScreenshots = true
        defer { isPreparingScreenshots = false }
        for item in items.prefix(screenshotsLeft) {
            guard let data = await read(item),
                  let photo = await CleanPhotoJPEG.makeAsync(from: data),
                  let image = UIImage(data: photo.jpeg)
            else {
                event = .screenshotUnreadable
                continue
            }
            let screenshot = ProblemReportScreenshot(
                id: UUID(),
                photo: photo,
                reserve: operations.makeOperation(),
                finalize: operations.makeOperation()
            )
            screenshots.append(screenshot)
            previews[screenshot.id] = image
        }
    }

    func removeScreenshot(_ id: UUID) {
        guard !isSending else { return }
        screenshots.removeAll { $0.id == id }
        previews[id] = nil
    }

    /// Sends the draft. A failure keeps it on screen, and sending again retries the same send.
    func send() async {
        guard let gateway, let diagnostics, canSend else { return }
        isSending = true
        defer { isSending = false }
        let message = trimmedDraft
        let content = [message] + screenshots.map(\.id.uuidString)
        let operation: SyncClientOperation
        if let pendingSend, pendingSend.content == content {
            operation = pendingSend.operation
        } else {
            if pendingSend != nil { startNewReport() }
            operation = operations.makeOperation()
        }
        pendingSend = (content, operation)
        do {
            try await gateway.send(
                reportID: reportID,
                message: message,
                screenshots: screenshots,
                diagnostics: diagnostics,
                operation: operation
            )
        } catch {
            event = .sendFailed(PaeoniaFailure(error))
            return
        }
        draft = ""
        screenshots = []
        previews = [:]
        self.diagnostics = nil
        reportID = UUID()
        pendingSend = nil
        event = .sent
        await load()
    }

    /// The server may have stored the earlier send although its answer was lost, so a changed
    /// report goes out as a new one, with its own uploads.
    private func startNewReport() {
        reportID = UUID()
        screenshots = screenshots.map {
            ProblemReportScreenshot(
                id: $0.id, photo: $0.photo,
                reserve: operations.makeOperation(), finalize: operations.makeOperation()
            )
        }
    }

    func consumeEvent() {
        event = nil
    }
}

/// Holds the report a person writes for as long as the tabs live. Another account or couple gets an
/// empty one, so a send or a screenshot that finishes late never lands in it.
final class ProblemReportKeeper {
    private struct Owner: Equatable {
        let userID: UUID?
        let coupleID: UUID?
    }

    private var owner: Owner?
    private var current: ProblemReportViewModel?

    func report(userID: UUID?, coupleID: UUID?) -> ProblemReportViewModel {
        let owner = Owner(userID: userID, coupleID: coupleID)
        if let current, self.owner == owner { return current }
        let report = ProblemReportViewModel()
        self.owner = owner
        current = report
        return report
    }
}
