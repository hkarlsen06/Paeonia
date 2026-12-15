import Foundation
import Observation

/// Drives "Download my data": asking for a copy, watching it get built, and
/// downloading it. The server builds the copy, so the person can leave the
/// screen while it works.
@Observable
final class DataExportViewModel {
    enum Notice: Equatable {
        case loadFailed(PaeoniaFailure)
        case requestFailed(PaeoniaFailure)
        case limitReached
        case downloadFailed(PaeoniaFailure)
        case notAvailable
        case diskFull
        case integrity
        case deleteFailed(PaeoniaFailure)
    }

    /// What the card shows. The server's copy decides it, plus the two things
    /// only this phone knows: a request being sent and a download running.
    enum Phase: Equatable {
        case loading
        case unavailable(PaeoniaFailure)
        case notRequested
        case sending
        case preparing(progress: Double)
        case ready(DataExport)
        case downloading(DataExport, DataExportDownloadProgress)
        case failed
        case expired

        /// The phase with its progress set to zero. A host animates the card's
        /// layout on this, so a new phase glides in and a progress update does not.
        var withoutProgress: Phase {
            switch self {
            case .preparing:
                .preparing(progress: 0)
            case let .downloading(export, _):
                .downloading(export, DataExportDownloadProgress(part: 0, partCount: 0, fraction: 0))
            default:
                self
            }
        }
    }

    private let service: DataExportService?

    private(set) var export: DataExport? {
        didSet {
            if oldValue != export { finishedSharing() }
        }
    }
    private(set) var hasLoaded = false
    private(set) var loadFailure: PaeoniaFailure?
    private(set) var isSending = false
    private(set) var downloadProgress: DataExportDownloadProgress?
    private(set) var notice: Notice?
    @ObservationIgnored private var transfer: Task<Void, Never>?
    @ObservationIgnored private var attempt = UUID()
    private var receipt: DataExportReceipt?
    var isConfirmingSave = false
    private(set) var filesToShare: [URL]?
    var hasUnavailableItems: Bool { (receipt?.unavailable ?? 0) > 0 }
    var needsRecovery: Bool { receipt?.needsRecovery == true }

    /// Whether the next copy holds photos, voice messages and drawings. They make
    /// most of a copy's size, so the person can leave them out.
    var includesFiles = true

    init(service: DataExportService? = DataExportServiceFactory.makeDefault()) {
        self.service = service
    }

    var phase: Phase {
        if let downloadProgress, let export {
            return .downloading(export, downloadProgress)
        }
        if isSending {
            return .sending
        }
        guard let export else {
            if hasLoaded { return .notRequested }
            return loadFailure.map(Phase.unavailable) ?? .loading
        }
        switch export.status {
        case .preparing:
            return .preparing(progress: export.progress)
        case .ready:
            return .ready(export)
        case .failed:
            return .failed
        case .expired:
            return .expired
        }
    }

    func load() async {
        guard let service else {
            notice = .loadFailed(.other)
            loadFailure = .other
            return
        }
        do {
            export = try await service.loadExport()
            hasLoaded = true
            loadFailure = nil
        } catch {
            guard !Task.isCancelled, !error.isCancellation else {
                return
            }
            notice = .loadFailed(PaeoniaFailure(error))
            loadFailure = PaeoniaFailure(error)
        }
    }

    /// Applies the server's progress as it changes. Runs until the screen's task
    /// is cancelled.
    func observe() async {
        guard let service else {
            return
        }
        for await latest in service.exportUpdates() {
            export = latest
            hasLoaded = true
            loadFailure = nil
        }
    }

    func prepare() async {
        guard let service, !isSending, export?.status != .preparing else {
            return
        }
        isSending = true
        defer { isSending = false }
        do {
            export = try await service.requestExport(includeFiles: includesFiles)
            hasLoaded = true
        } catch DataExportServiceError.limitReached {
            notice = .limitReached
        } catch {
            guard !Task.isCancelled, !error.isCancellation else {
                return
            }
            notice = .requestFailed(PaeoniaFailure(error))
        }
    }

    func download() {
        guard let service, let export, transfer == nil, receipt == nil else { return }
        let id = UUID()
        attempt = id
        downloadProgress = .init(part: 1, partCount: max(export.partCount, 1), fraction: 0)
        transfer = Task { [weak self] in
            do {
                let copy = try await service.downloadFiles(of: export) { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.attempt == id, self.downloadProgress != nil else { return }
                        self.downloadProgress = progress
                    }
                }
                guard let self, id == attempt, !Task.isCancelled else { return }
                receipt = copy
                transfer = nil
                downloadProgress = nil
                isConfirmingSave = true
            } catch {
                await self?.handleDownloadError(error, id: id)
            }
        }
    }

    func confirmSave() {
        guard let service, let export, let receipt, transfer == nil else { return }
        let id = attempt
        isConfirmingSave = false
        transfer = Task { [weak self] in
            do {
                try await service.transfer(export).recheck(receipt)
                guard let self, id == attempt, !Task.isCancelled else { return }
                filesToShare = receipt.files
                transfer = nil
            } catch {
                await self?.handleDownloadError(error, id: id)
            }
        }
    }

    private func handleDownloadError(_ error: Error, id: UUID) async {
        guard attempt == id else { return }
        transfer = nil
        finishedSharing()
        guard !Task.isCancelled, !error.isCancellation else { return }
        switch error {
        case DataExportServiceError.notAvailable:
            notice = .notAvailable
            await load()
        case DataExportServiceError.diskFull:
            notice = .diskFull
        case DataExportServiceError.integrity:
            notice = .integrity
        default:
            notice = .downloadFailed(PaeoniaFailure(error))
        }
    }

    /// Cancels an in-flight transfer or removes its plaintext copy after sharing or dismissal.
    func finishedSharing() {
        attempt = UUID()
        transfer?.cancel()
        transfer = nil
        downloadProgress = nil
        filesToShare = nil
        isConfirmingSave = false
        receipt?.workspace.remove()
        receipt = nil
    }

    func deleteCopy() async {
        guard let service, let export else {
            return
        }
        finishedSharing()
        do {
            try await service.deleteExport(export)
            await load()
        } catch {
            guard !Task.isCancelled, !error.isCancellation else {
                return
            }
            notice = .deleteFailed(PaeoniaFailure(error))
        }
    }

    func dismissNotice() {
        notice = nil
    }
}

nonisolated extension DataExportService {
    /// Emits the newest copy now and again whenever it changes on the server.
    /// Nil means the person never asked for one. The stream ends when the
    /// consuming task is cancelled.
    func exportUpdates() -> AsyncStream<DataExport?> {
        ScreenLiveUpdates.values(
            "dataExportStatus:get_data_export",
            as: RemoteDataExport?.self
        ) { row in
            row?.export
        }
    }
}
