import Foundation

private extension LocationMapViewModel {
    static let consentVersion = "location-sharing-v4"
}

extension LocationMapViewModel {
    enum RemovalStatus {
        case pending
        case confirmed
    }

    /// A relaunch forgets the in-memory choice, but the unsent request survives it.
    /// Neither an empty cache nor the switch moving to off confirms a deletion.
    func removalStatus(for snapshot: LocationVisibilitySnapshot?) async -> RemovalStatus? {
        guard let snapshot, !snapshot.viewerSharingEnabled else { return nil }
        let userID = snapshot.ownerUserID
        if await visibilityStore.hasPendingRemoval(ownerUserID: userID, coupleID: snapshot.coupleID) {
            return .pending
        }
        guard let operations = try? await pendingOperationStore.inFlightOperations(
            ownerUserID: userID,
            kind: .updateLocationSharingPreference
        ) else { return locationRemoval }
        for operation in operations {
            guard let data = operation.requestData,
                  let payload = try? JSONDecoder().decodeQueuedPayload(LocationSharingOperationPayload.self, from: data)
            else { return .pending }
            if payload.coupleID == snapshot.coupleID, !payload.isEnabled { return .pending }
        }
        return locationRemoval == nil ? nil : .confirmed
    }

    func setSharingEnabled(_ enabled: Bool) async {
        refreshAuthorizationState()
        guard enabled != sharingEnabled,
              let currentUserID = identity.currentUserID,
              let coupleID = identity.coupleID,
              let operationID = beginOperation(.sharingChange)
        else {
            return
        }

        let operationIdentity = identity
        defer { finishOperation(operationID) }
        // Read before the capture, which may show the system prompt and change it.
        let permissionWasUndecided = authorizationState == .notDetermined

        let previousValue = sharingEnabled
        let previousPause = pausedUntil
        unansweredOn = nil
        showSharingChoice(enabled)

        do {
            try await persistSharingChange(
                ownerUserID: currentUserID,
                coupleID: coupleID,
                enabled: enabled,
                operationID: operationID,
                operationIdentity: operationIdentity
            )

            await syncAfterLocalChange()
            try requireCurrent(operationID, identity: operationIdentity)
            if enabled {
                waitForPartnerLocationAfterTurningSharingOn()
            } else {
                // Turning sharing back on later does not lift this on the server.
                locationsRefusedThrough = Date()
            }
            // The server may have kept another choice, and a reload leaves the switch alone until then.
            finishOperation(operationID)
            await reload()
        } catch LocationOperationAbort.superseded {
            return
        } catch {
            await restoreSharingChange(
                previousValue: previousValue,
                previousPause: previousPause,
                operationIdentity: operationIdentity,
                permissionWasUndecided: permissionWasUndecided,
                error: error
            )
        }
    }

    /// The choice on screen at a tap, so the server can tell whether the tap still answers its newest
    /// one. Call it before anything else waits.
    func seenSharingChoice(ownerUserID: UUID, coupleID: UUID) async -> SeenSharingChoice {
        let shown = loadedVisibility
        let tappedAt = Date()
        let queued = try? await pendingOperationStore.inFlightOperations(
            ownerUserID: ownerUserID, kind: .updateLocationSharingPreference
        ).last { $0.coupleID == nil || $0.coupleID == coupleID }
        if let queued {
            return SeenSharingChoice(waitingOperationID: queued.operation.id, tappedAt: tappedAt)
        }
        // The answer to this phone's last choice may have been stored since the screen was drawn.
        let stored = try? await visibilityStore.load(ownerUserID: ownerUserID, coupleID: coupleID)
        let seen = stored?.viewerChoice == shown?.viewerChoice ? stored : shown
        return SeenSharingChoice(version: seen?.viewerChoiceVersion, tappedAt: tappedAt)
    }

    /// An On from before a relaunch that still waits in the outbox.
    func queuedOn(for snapshot: LocationVisibilitySnapshot?) async -> UUID? {
        guard let snapshot, snapshot.viewerSharingEnabled, let queued = try? await pendingOperationStore
            .inFlightOperations(ownerUserID: snapshot.ownerUserID, kind: .updateLocationSharingPreference).last,
            let data = queued.requestData,
            let payload = try? JSONDecoder().decodeQueuedPayload(LocationSharingOperationPayload.self, from: data),
            payload.coupleID == snapshot.coupleID, payload.isEnabled, payload.pausedUntil == nil else { return nil }
        return queued.operation.id
    }

    @discardableResult
    func enqueueLocationPreference(
        ownerUserID: UUID,
        coupleID: UUID,
        isEnabled: Bool,
        pausedUntil: Date? = nil,
        seen: SeenSharingChoice,
        source: LocationSharingSource
    ) async throws -> UUID {
        let operation = operationProvider.makeOperation()
        let payload = LocationSharingOperationPayload(
            coupleID: coupleID,
            isEnabled: isEnabled,
            consentVersion: isEnabled ? Self.consentVersion : nil,
            source: source,
            pausedUntil: pausedUntil,
            seen: seen
        )
        try await pendingOperationStore.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: ownerUserID,
                operation: operation,
                operationKind: .updateLocationSharingPreference,
                idempotencyScope: [
                    "location-preference",
                    coupleID.uuidString.lowercased(),
                    operation.id.uuidString.lowercased(),
                ].joined(separator: ":"),
                requestData: try encoder.encode(payload),
                coupleID: coupleID
            )
        )
        return operation.id
    }

    private func persistSharingChange(
        ownerUserID: UUID,
        coupleID: UUID,
        enabled: Bool,
        operationID: UUID,
        operationIdentity: LocationIdentity
    ) async throws {
        let ensureCurrent = { [self] in
            try requireCurrent(operationID, identity: operationIdentity)
        }
        // Before the lookup, which can take so long that the other phone turns sharing off meanwhile.
        let seen = await seenSharingChoice(ownerUserID: ownerUserID, coupleID: coupleID)
        let capturedLocation = try await captureLocationForSharing(enabled: enabled)
        try ensureCurrent()

        try await visibilityStore.setViewerSharingEnabled(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            isEnabled: enabled,
            updatedAt: Date()
        )
        try ensureCurrent()

        let choice = try await enqueueLocationPreference(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            isEnabled: enabled,
            seen: seen,
            source: .settingsToggle
        )
        try ensureCurrent()
        unansweredOn = enabled ? choice : nil

        if let capturedLocation {
            try await saveFirstFix(
                capturedLocation,
                ownerUserID: ownerUserID,
                coupleID: coupleID,
                ensureCurrent: ensureCurrent
            )
        } else {
            try? await ownLocationStore.delete(ownerUserID: ownerUserID, coupleID: coupleID)
            await dropQueuedLocationUploads(
                ownerUserID: ownerUserID,
                keeping: nil,
                reason: "cancelled because location sharing was turned off"
            )
        }
        try ensureCurrent()
    }

    /// The fix to send along with turning sharing on. Nil when sharing is turned off,
    /// or when no fix is available right now.
    private func captureLocationForSharing(enabled: Bool) async throws -> LocationPoint? {
        guard enabled else { return nil }
        do {
            return try await captureCurrentLocation()
        } catch ForegroundLocationCaptureError.unavailable
            where locationCapture.authorizationState == .authorized {
            // The durable sharing choice does not depend on one GPS fix.
            // A later foreground refresh can fill in the current location,
            // and the map card offers a retry meanwhile.
            show(.locationUnavailable)
            return nil
        }
    }

    private func saveFirstFix(
        _ location: LocationPoint,
        ownerUserID: UUID,
        coupleID: UUID,
        ensureCurrent: () throws -> Void
    ) async throws {
        do {
            try await saveAndEnqueueOwnLocation(
                ownerUserID: ownerUserID,
                coupleID: coupleID,
                location: location,
                source: .settingsToggle,
                ensureCurrent: ensureCurrent
            )
        } catch LocationOperationAbort.superseded {
            throw LocationOperationAbort.superseded
        } catch {
            // The preference is already safely cached and queued. Keep the
            // user's choice even if saving this first fix fails; a later
            // foreground refresh can try the latest location again.
            try ensureCurrent()
            show(.saveFailed)
        }
    }

    private func restoreSharingChange(
        previousValue: Bool,
        previousPause: Date?,
        operationIdentity: LocationIdentity,
        permissionWasUndecided: Bool,
        error: any Error
    ) async {
        guard identity == operationIdentity,
              let ownerUserID = operationIdentity.currentUserID,
              let coupleID = operationIdentity.coupleID
        else { return }
        refreshAuthorizationState()
        restoreSharingValue(previousValue)
        // Nothing was queued for this value, so it is not waiting on the server.
        try? await visibilityStore.setViewerSharing(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            choice: ViewerSharingChoice(isEnabled: previousValue, pausedUntil: previousPause),
            updatedAt: Date(),
            isPendingConfirmation: false
        )
        guard identity == operationIdentity else { return }
        // Tapping "Don't Allow" on the system prompt is a choice, not an
        // error. The map card already shows how to turn location on later.
        let declinedSystemPrompt = permissionWasUndecided
            && (error as? ForegroundLocationCaptureError) == .authorizationDenied
        if !declinedSystemPrompt {
            show(notice(for: error))
        }
        await reload()
    }
}
