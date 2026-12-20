import CryptoKit
import Darwin
import Foundation
import Synchronization

/// The app signs one status check for the approved pair. WidgetKit gets no
/// content key, signing key, download authorization or private feed access.
nonisolated struct WidgetProjectionApproval: Sendable, Equatable {
    static let path = "Widget/approval"
    static let route = "widgetProjection:status"
    static let ownerKey = "paeonia.widgetSync.currentUserID"
    private static let drawingPath = "Widget/current.json"
    private static let previewDirectory = "Widget/previews"

    struct Status: Decodable, Sendable {
        enum State: String, Decodable, Sendable {
            case current
            case approvalPending = "approval_pending"
        }
        let status: State
        let partnerPhoto: UUID?
        let activeRevision: UUID?

        enum CodingKeys: String, CodingKey {
            case status
            case partnerPhoto = "partner_photo_asset_id"
            case activeRevision = "active_revision_id"
        }
    }

    let proof: String
    private let scope: [String]
    private var owner: String { scope[1] }
    private var personal: Bool { scope[4] == "-" }

    func belongs(to user: UUID?) -> Bool { owner == user?.encryptionID }

    static func read(in container: URL) throws -> Self {
        let data = try WidgetProjection.read(container.appending(path: path), in: container)
        guard let proof = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        let fields = proof.components(separatedBy: ".")
        guard fields.count == 9, fields[0] == "widget1", fields[7] == route,
              fields[1...3].allSatisfy({ UUID(uuidString: $0) != nil }),
              fields[4...6].allSatisfy({ UUID(uuidString: $0) != nil }) || fields[4...6].allSatisfy({ $0 == "-" }),
              Data(base64Encoded: fields[8])?.count == 64 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Self(proof: proof, scope: Array(fields.prefix(7)))
    }

    /// The preview key is device-only. Rotate it before a new owner, archive,
    /// device or relationship can publish in this same container.
    #if !WIDGET_EXTENSION
    private struct FileFingerprint: Equatable, Sendable {
        let ino: UInt64
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private struct InstalledRecord: Sendable {
        let scope: [String]
        let fingerprint: FileFingerprint
        let keyGeneration: UInt64
    }

    private static let installedCache = Mutex<[String: InstalledRecord]>([:])

    private static func fileFingerprint(at url: URL) -> FileFingerprint? {
        var info = stat()
        guard Darwin.lstat(url.path, &info) == 0 else { return nil }
        return FileFingerprint(
            ino: info.st_ino,
            size: info.st_size,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec
        )
    }

    private static func recordInstalled(scope: [String], in container: URL) {
        let url = container.appending(path: path)
        guard let fingerprint = fileFingerprint(at: url) else { return }
        let key = container.standardizedFileURL.path
        let record = InstalledRecord(
            scope: scope,
            fingerprint: fingerprint,
            keyGeneration: WidgetProjectionKeychain.currentRemovalGeneration
        )
        installedCache.withLock { $0[key] = record }
    }

    private static func invalidateInstalledCache(in container: URL) {
        let key = container.standardizedFileURL.path
        _ = installedCache.withLock { $0.removeValue(forKey: key) }
    }

    private static func isCachedUnchanged(_ session: EncryptionSession, waiting: Bool, in container: URL) -> Bool {
        let key = container.standardizedFileURL.path
        guard let cached = installedCache.withLock({ $0[key] }),
              cached.keyGeneration == WidgetProjectionKeychain.currentRemovalGeneration
        else { return false }
        let scopeMatches: Bool = if waiting {
            cached.scope.starts(with: installation(session))
        } else {
            cached.scope == approvedScope(session)
        }
        guard scopeMatches,
              let current = fileFingerprint(at: container.appending(path: path)),
              current == cached.fingerprint
        else { return false }
        return true
    }

    static func install(_ session: EncryptionSession, waiting: Bool, in container: URL) throws {
        if isCachedUnchanged(session, waiting: waiting, in: container) {
            return
        }
        do {
            try rotate(session, waiting: waiting, in: container)
        } catch is WidgetPayloadFileLock.Busy {
            // Without the lock, only an approval this install would leave as it is may stay.
            // Anything else is removed, never written. The next check installs it.
            guard let current = try? read(in: container), keeps(current, session, waiting: waiting) else {
                return try revoke(in: container)
            }
            recordInstalled(scope: current.scope, in: container)
        }
    }

    /// Callers run on the main actor, so wait only briefly. A busy lock keeps an unchanged approval.
    private static let installWait: Duration = .milliseconds(250)

    private static func installation(_ session: EncryptionSession) -> [String] {
        let me = session.identity
        return ["widget1", me.userID.encryptionID, session.archiveID.encryptionID, me.deviceID.encryptionID]
    }

    /// The scope a ready session approves, or nil when its relationship keys are incomplete.
    private static func approvedScope(_ session: EncryptionSession) -> [String]? {
        let me = session.identity
        if me.coupleID != nil || me.partnerID != nil || me.epochID != nil {
            guard me.coupleID != nil, me.partnerID != nil,
                  let epoch = me.epochID, session.epochs[epoch] != nil else { return nil }
        }
        return installation(session) + [
            me.coupleID?.encryptionID ?? "-", me.partnerID?.encryptionID ?? "-", me.epochID?.encryptionID ?? "-"
        ]
    }

    /// Whether `install` leaves this approval exactly as it is.
    private static func keeps(_ approval: Self, _ session: EncryptionSession, waiting: Bool) -> Bool {
        if waiting { return approval.scope.starts(with: installation(session)) }
        return approval.scope == approvedScope(session)
    }

    private static func rotate(_ session: EncryptionSession, waiting: Bool, in container: URL) throws {
        try WidgetPayloadFileLock.withExclusiveAccess(in: container, waitingAtMost: installWait) {
            let url = container.appending(path: path)
            if FileManager.default.fileExists(atPath: url.path) {
                // A locked keychain is temporary. Never treat that as another account.
                _ = try WidgetProjectionKeychain.previews(in: container).forWriting()
            }
            let previous = try? read(in: container)
            // Waiting cannot grant a new pair. Keep only the same installation's
            // existing scope, subject to the server's device and membership checks.
            if waiting {
                if let previous, previous.scope.starts(with: installation(session)) {
                    recordInstalled(scope: previous.scope, in: container)
                } else {
                    try revoke(in: container)
                }
                return
            }
            guard let scope = approvedScope(session) else { return try revoke(in: container) }
            if previous?.scope == scope {
                recordInstalled(scope: scope, in: container)
                return
            }
            if previous?.scope.starts(with: Array(scope.prefix(6))) != true { try revoke(in: container) }
            let header = (scope + [route]).joined(separator: ".")
            let signature = try session.signingKey.signature(for: Data(header.utf8)).rawRepresentation
            let proof = Data((header + "." + signature.base64EncodedString()).utf8)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try WidgetProjection.write(proof, to: url, in: container)
            recordInstalled(scope: scope, in: container)
        }
    }

    /// A directory reply from a previous login cannot revoke a new grant.
    /// A partner changing their keys alone does not end this membership.
    func observe(
        owner: UUID, session: EncryptionIdentity?, membership: (couple: UUID?, partner: UUID?), in container: URL,
        installationIsActive: (UUID, UUID) -> Bool?
    ) throws {
        guard belongs(to: owner), let archive = UUID(uuidString: scope[2]),
              let device = UUID(uuidString: scope[3]) else { return }
        if let session {
            guard session.userID == owner, session.deviceID == device else { return }
            if let epoch = session.epochID, epoch.encryptionID != scope[6] { return }
        }
        guard let active = installationIsActive(archive, device) else { return }
        let matches = membership.couple?.encryptionID == scope[4] && membership.partner?.encryptionID == scope[5]
        if !active || (!personal && !matches) {
            try signedOut(in: container)
        }
    }
    #endif

    static func permitsPreview(in container: URL, defaults: UserDefaults?, drawing: Bool) -> Bool {
        guard let owner = defaults?.string(forKey: ownerKey),
              let approval = try? read(in: container) else { return false }
        return approval.owner == owner.lowercased() && (drawing || !approval.personal)
    }

    private struct Published: Sendable {
        let approval: WidgetProjectionApproval
        let photo: String?
        let drawing: WidgetSharePayload?

        init(in container: URL) throws {
            approval = try read(in: container)
            photo = WidgetPhotoPayload.load(in: container)?.mediaAssetID
            let data = try? WidgetProjection.read(container.appending(path: drawingPath), in: container)
            drawing = data.flatMap { try? WidgetSharePayload.decoder().decode(WidgetSharePayload.self, from: $0) }
        }
    }

    /// A reply can arrive after a sign-out, a new key or a newer publication.
    /// Compare under the same lock the app uses for its final file swap, running the
    /// lock wait, file I/O, and decryption off the main actor.
    @MainActor
    static func refresh(
        in container: URL, defaults: UserDefaults?, current: () -> Bool,
        readStatus: (String) async throws -> Status
    ) async throws {
        guard current() else { return }
        let initialOwner = defaults?.string(forKey: ownerKey)?.lowercased()
        let published: Published? = try await WidgetPayloadFileLock.withExclusiveAccessAsync(in: container) {
            guard FileManager.default.fileExists(atPath: container.appending(path: path).path) else {
                return nil
            }
            let captured = try Published(in: container)
            guard captured.approval.owner == initialOwner else {
                try revoke(in: container)
                return nil
            }
            return captured
        }
        // Before pairing only the inviter's own local drawing is displayable.
        // Never send a personal scope to a relationship endpoint.
        guard let published, !published.approval.personal else { return }
        let result: Status?
        do {
            result = try await readStatus(published.approval.proof)
        } catch let error as PaeoniaConvexError {
            switch error {
            case .notAuthenticated, .http(401, _), .http(403, _),
                 .server(code: PaeoniaConvexError.accessDeniedCode?, message: _):
                result = nil
            default: throw error
            }
        }
        guard current() else { return }
        let latestOwner = defaults?.string(forKey: ownerKey)?.lowercased()
        let canPublishRemoteDrawing = WidgetPendingPublication.canPublishRemoteDrawing(in: defaults)
        try await WidgetPayloadFileLock.withExclusiveAccessAsync(in: container) {
            guard let visible = try? Published(in: container),
                  visible.approval == published.approval else { return }
            guard let result, visible.approval.owner == latestOwner else {
                try revoke(in: container)
                return
            }
            try removeWithdrawnPreviews(
                visible, comparedWith: published, status: result, in: container,
                canPublishRemoteDrawing: canPublishRemoteDrawing
            )
        }
    }

    /// Both approved and waiting readers must honor an intervening removal.
    private static func removeWithdrawnPreviews(
        _ visible: Published, comparedWith published: Published, status: Status,
        in container: URL, canPublishRemoteDrawing: Bool
    ) throws {
        if let photo = visible.photo, photo == published.photo,
           status.partnerPhoto?.encryptionID != photo.lowercased() {
            WidgetPhotoProjection.remove(in: container)
        }
        guard let drawing = visible.drawing, drawing == published.drawing,
              status.activeRevision?.encryptionID != drawing.revisionID.lowercased(),
              canPublishRemoteDrawing else { return }
        // The app can already be rendering the next revision in this
        // directory. Remove only the files named by this publication.
        try remove(drawingPath, in: container)
        for path in drawing.previews.values where path.wholeMatch(of: /Widget\/previews\/[a-zA-Z0-9._-]+\.png/) != nil {
            try remove(path, in: container)
        }
    }

    func signedOut(in container: URL) throws {
        try WidgetPayloadFileLock.removing(in: container) {
            guard self == (try? Self.read(in: container)) else { return }
            try Self.revoke(in: container)
        }
    }

    private static func revoke(in container: URL) throws {
        #if !WIDGET_EXTENSION
        invalidateInstalledCache(in: container)
        #endif
        try WidgetProjectionKeychain.previews(in: container).remove()
        #if os(iOS) && !WIDGET_EXTENSION
        // Invalidate a rendered timeline as well as its source. This path
        // can run before the app reaches its normal relationship purge.
        if container == PaeoniaAppGroup.containerURL,
           FileManager.default.fileExists(atPath: container.appending(path: path).path) {
            Task { await WidgetCenterReloader().reloadWidget() }
        }
        #endif
        WidgetPhotoProjection.remove(in: container)
        try remove(drawingPath, in: container)
        try remove(previewDirectory, in: container)
        try remove(path, in: container)
    }

    private static func remove(_ relative: String, in container: URL) throws {
        do { try FileManager.default.removeItem(at: container.appending(path: relative)) }
        catch CocoaError.fileNoSuchFile {}
    }
}
