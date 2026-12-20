import Foundation

nonisolated struct LocationSharingPendingOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .updateLocationSharingPreference

    private let gateway: any LocationGateway
    private let visibilityStore: any LocationVisibilitySnapshotPersisting

    init(
        gateway: any LocationGateway,
        visibilityStore: any LocationVisibilitySnapshotPersisting
    ) {
        self.gateway = gateway
        self.visibilityStore = visibilityStore
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing location preference payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(LocationSharingOperationPayload.self, from: requestData)
        let response = try await gateway.updateLocationSharingPreference(
            ownerUserID: operation.ownerUserID,
            payload: payload,
            operation: operation.operation
        )
        if let response, response.userID != operation.ownerUserID || response.coupleID != payload.coupleID {
            return .terminalFailure("Location sharing identity changed")
        }
        // A newer choice may be waiting behind this one. Its own answer is the
        // one that should reach the local store.
        let otherChoicesPending = try await context.pendingOperationStore.inFlightOperations(
            ownerUserID: operation.ownerUserID,
            kind: .updateLocationSharingPreference
        ).contains { $0.operation.id != operation.operation.id }
        try await visibilityStore.confirmViewerSharing(
            ownerUserID: response?.userID ?? operation.ownerUserID,
            coupleID: response?.coupleID ?? payload.coupleID,
            // The server's answer wins. It clears a pause whose end passed while the phone was offline.
            confirmation: ViewerSharingConfirmation(
                submitted: ViewerSharingChoice(isEnabled: payload.isEnabled, pausedUntil: payload.pausedUntil),
                confirmed: ViewerSharingChoice(
                    isEnabled: response?.isEnabled ?? payload.isEnabled,
                    pausedUntil: response.map { $0.pausedUntil } ?? payload.pausedUntil
                )
            ),
            updatedAt: response?.updatedAt ?? Date(),
            otherChoicesPending: otherChoicesPending
        )

        return .succeeded
    }
}

nonisolated struct LatestLocationPendingOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .updateLatestPartnerLocation

    private let gateway: any LocationGateway
    private let ownLocationStore: any OwnLocationSnapshotPersisting

    init(
        gateway: any LocationGateway,
        ownLocationStore: any OwnLocationSnapshotPersisting
    ) {
        self.gateway = gateway
        self.ownLocationStore = ownLocationStore
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context _: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing latest location payload")
        }

        let reference = try JSONDecoder().decodeQueuedPayload(LatestLocationReference.self, from: requestData)
        guard let own = try await ownLocationStore.load(
            ownerUserID: operation.ownerUserID, coupleID: reference.coupleID
        ), own.pendingOperationID == operation.operation.id else {
            return .terminalFailure("Location upload was superseded")
        }
        let payload = LatestPartnerLocationOperationPayload(
            coupleID: reference.coupleID, location: own.location, source: own.source
        )
        do {
            let response = try await gateway.updateLatestPartnerLocation(
                ownerUserID: operation.ownerUserID,
                payload: payload, operation: operation.operation
            )
            if let response, response.coupleID != payload.coupleID || response.userID != operation.ownerUserID {
                return .terminalFailure("Location upload identity changed")
            }
            try await ownLocationStore.finishUpload(
                ownerUserID: operation.ownerUserID, coupleID: payload.coupleID, operationID: operation.operation.id,
                result: .accepted(response.map { confirmedSnapshot($0, source: payload.source) })
            )
            return .succeeded
        } catch where Self.isPermanentRejection(error) {
            // A newer request may own the map pin already. Only discard this operation's pin.
            try await ownLocationStore.finishUpload(
                ownerUserID: operation.ownerUserID, coupleID: payload.coupleID, operationID: operation.operation.id,
                result: .rejected
            )
            return .terminalFailure("Location update rejected: \(error.logDescription)")
        }
    }

    private func confirmedSnapshot(
        _ response: LatestPartnerLocationUpdateResponse, source: LocationSharingSource
    ) -> OwnLocationSnapshot {
        OwnLocationSnapshot(
            ownerUserID: response.userID,
            coupleID: response.coupleID,
            location: LocationPoint(
                latitude: response.latitude, longitude: response.longitude, accuracyMeters: response.accuracyMeters,
                capturedAt: response.capturedAt, updatedAt: response.updatedAt
            ),
            source: source,
            pendingOperationID: nil,
            updatedAt: response.updatedAt
        )
    }

    /// The server also answers `42501` for a sign-in it can't see yet and for
    /// access that may come back, so only the "sharing is off" refusal stops it.
    private static func isPermanentRejection(_ error: any Error) -> Bool {
        guard case let .server(code, _) = error as? PaeoniaConvexError else {
            return false
        }
        return code == "23514" || isSharingOffRejection(error) || isPausedRejection(error)
    }

    /// The server refused because this person paused sharing. A position
    /// that waited through the pause is out of date, so it is dropped, not retried.
    static func isPausedRejection(_ error: any Error) -> Bool {
        guard case let .server(code, message) = error as? PaeoniaConvexError else {
            return false
        }
        return code == PaeoniaConvexError.accessDeniedCode
            && message.contains("location sharing is paused")
    }

    /// The server refused because sharing is off for this person.
    static func isSharingOffRejection(_ error: any Error) -> Bool {
        guard case let .server(code, message) = error as? PaeoniaConvexError else {
            return false
        }
        return code == PaeoniaConvexError.accessDeniedCode
            && message.contains("location sharing must be enabled")
    }
}
