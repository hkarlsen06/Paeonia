import CryptoKit
import Foundation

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
    static func install(_ session: EncryptionSession, waiting: Bool, in container: URL) throws {
        do {
            try rotate(session, waiting: waiting, in: container)
        } catch is WidgetPayloadFileLock.Busy {
            // An unchanged approval could outlive this login. Without the lock, only removing is safe.
            try revoke(in: container)
        }
    }

    private static func rotate(_ session: EncryptionSession, waiting: Bool, in container: URL) throws {
        let me = session.identity
        let installation = ["widget1", me.userID.encryptionID, session.archiveID.encryptionID, me.deviceID.encryptionID]
        try WidgetPayloadFileLock.withExclusiveAccess(in: container) {
            let url = container.appending(path: path)
            if FileManager.default.fileExists(atPath: url.path) {
                // A locked keychain is temporary. Never treat that as another account.
                _ = try WidgetProjectionKeychain.previews(in: container).forWriting()
            }
            let previous = try? read(in: container)
            // Waiting cannot grant a new pair. Keep only the same installation's
            // existing scope, subject to the server's device and membership checks.
            if waiting {
                if previous?.scope.starts(with: installation) != true { try revoke(in: container) }
                return
            }
            if me.coupleID != nil || me.partnerID != nil || me.epochID != nil {
                guard me.coupleID != nil, me.partnerID != nil,
                      let epoch = me.epochID, session.epochs[epoch] != nil else {
                    return try revoke(in: container)
                }
            }
            let pair = installation + [me.coupleID?.encryptionID ?? "-", me.partnerID?.encryptionID ?? "-"]
            let scope = pair + [me.epochID?.encryptionID ?? "-"]
            guard previous?.scope != scope else { return }
            if previous?.scope.starts(with: pair) != true { try revoke(in: container) }
            let header = (scope + [route]).joined(separator: ".")
            let signature = try session.signingKey.signature(for: Data(header.utf8)).rawRepresentation
            let proof = Data((header + "." + signature.base64EncodedString()).utf8)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try WidgetProjection.write(proof, to: url, in: container)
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

    private struct Published {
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
    /// Compare under the same lock the app uses for its final file swap.
    @MainActor
    static func refresh(
        in container: URL, defaults: UserDefaults?, current: () -> Bool,
        readStatus: (String) async throws -> Status
    ) async throws {
        let published: Published? = try WidgetPayloadFileLock.withExclusiveAccess(in: container) {
            guard current(), FileManager.default.fileExists(atPath: container.appending(path: path).path) else {
                return nil
            }
            let captured = try Published(in: container)
            guard captured.approval.owner == defaults?.string(forKey: ownerKey)?.lowercased() else {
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
        try WidgetPayloadFileLock.withExclusiveAccess(in: container) {
            guard current(), let visible = try? Published(in: container),
                  visible.approval == published.approval else { return }
            guard let result, visible.approval.owner == defaults?.string(forKey: ownerKey)?.lowercased() else {
                try revoke(in: container)
                return
            }
            try removeWithdrawnPreviews(
                visible, comparedWith: published, status: result, in: container, defaults: defaults
            )
        }
    }

    /// Both approved and waiting readers must honor an intervening removal.
    private static func removeWithdrawnPreviews(
        _ visible: Published, comparedWith published: Published, status: Status,
        in container: URL, defaults: UserDefaults?
    ) throws {
        if let photo = visible.photo, photo == published.photo,
           status.partnerPhoto?.encryptionID != photo.lowercased() {
            WidgetPhotoProjection.remove(in: container)
        }
        guard let drawing = visible.drawing, drawing == published.drawing,
              status.activeRevision?.encryptionID != drawing.revisionID.lowercased(),
              WidgetPendingPublication.canPublishRemoteDrawing(in: defaults) else { return }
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
