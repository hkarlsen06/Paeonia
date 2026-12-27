import Foundation

protocol LocationGateway: Actor {
    func updateLocationSharingPreference(
        ownerUserID: UUID?,
        payload: LocationSharingOperationPayload,
        operation: SyncClientOperation
    ) async throws -> LocationSharingPreferenceUpdateResponse?
    func updateLatestPartnerLocation(
        ownerUserID: UUID,
        payload: LatestPartnerLocationOperationPayload,
        operation: SyncClientOperation
    ) async throws -> LatestPartnerLocationUpdateResponse?
}

actor LiveLocationGateway: LocationGateway {
    private let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func updateLocationSharingPreference(
        ownerUserID: UUID?,
        payload: LocationSharingOperationPayload,
        operation: SyncClientOperation
    ) async throws -> LocationSharingPreferenceUpdateResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let answer = try await saveSharingChoice(ownerUserID: ownerUserID, payload: payload, operation: operation)
        if let answer, !answer.isEnabled || answer.pausedUntil != nil {
            // Opt-out works from the paywall even if the archive is locked.
            try? client.encryption.forgetLatest("location_fix", object: answer.userID.encryptionID)
        }
        return answer
    }

    private func saveSharingChoice(
        ownerUserID: UUID?,
        payload: LocationSharingOperationPayload,
        operation: SyncClientOperation
    ) async throws -> LocationSharingPreferenceUpdateResponse? {
        var request = UpdateLocationSharingPreferenceRequest(payload: payload, operation: operation)
        var followsSeenChoice = payload.isEnabled
        // A withdrawal only reads the current choice when another one waits behind it, and goes out
        // even if that read fails.
        let current: ServerSharingChoice? = if payload.isEnabled {
            try await currentChoice(in: payload.coupleID)
        } else if payload.seen != nil {
            try? await currentChoice(in: payload.coupleID)
        } else {
            nil
        }
        if let current {
            let order = SharingChoiceOrder(
                submitted: ViewerSharingChoice(isEnabled: payload.isEnabled, pausedUntil: payload.pausedUntil),
                seen: payload.seen, queuedAt: operation.localCreatedAt
            )
            switch order.verdict(against: current.forOrder, now: Date()) {
            case let .send(createdAt):
                request.localCreatedAt = createdAt
            case .keepsCurrent:
                guard let ownerUserID else { throw ContentProtectionError.wrongContext }
                return current.answer(to: ownerUserID)
            }
            if payload.isEnabled {
                request.expectedChoiceAt = current.choiceAt
            } else {
                followsSeenChoice = order.follows(current.forOrder)
            }
        }
        let rows: [LocationSharingPreferenceUpdateResponse] = try await client.mutation(
            "location:update_location_sharing_preference",
            args: LocationWrite(request, ownerID: ownerUserID, coupleID: payload.coupleID)
        )
        var answer = rows.first
        answer?.followsSeenChoice = followsSeenChoice
        return answer
    }

    func updateLatestPartnerLocation(
        ownerUserID: UUID,
        payload: LatestPartnerLocationOperationPayload,
        operation: SyncClientOperation
    ) async throws -> LatestPartnerLocationUpdateResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let request = UpdateLatestPartnerLocationRequest(payload: payload, operation: operation)
        let rows: [LatestPartnerLocationUpdateResponse] = try await client.mutation(
            "location:update_latest_partner_location",
            args: LocationWrite(request, ownerID: ownerUserID, coupleID: payload.coupleID)
        )

        if let row = rows.first, row.clientOperationID == operation.id, row.coupleID == payload.coupleID,
           row.userID == ownerUserID, let confirmation = row.meetingConfirmation {
            let identity = try client.encryption.requireIdentity()
            guard identity.userID == ownerUserID, identity.coupleID == payload.coupleID,
                  await Self.permitsMeeting(for: identity),
                  try identity == client.encryption.requireIdentity() else { return row }
            try Task.checkCancellation()
            try await client.mutation("location:confirm_meeting", args: confirmation)
        }
        return rows.first
    }

    nonisolated static func permitsMeeting(for identity: EncryptionIdentity) async -> Bool {
        guard PaeoniaLocalStore.isReadable else { return false }
        let store = SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container)
        return (try? await store.localSharingSnapshot(for: identity)) != nil
    }

    /// Sends the state and returns the choice the server keeps. The server
    /// only keeps the choice on while sharing is on. Called directly, not
    /// through the outbox, since the newest state replaces any older one.
    func reportDeviceState(_ state: LocationDeviceState, reportedAt: Date) async throws -> Bool {
        try await PaeoniaSignedIn.require(isSignedIn)

        var request = ReportLocationDeviceStateRequest(state: state, reportedAt: reportedAt)
        if state.updatesWhileClosed == true {
            let current = try await currentChoice(in: state.coupleID)
            request.expectedChoiceAt = current.choiceAt
            request.expectedDeviceStateAt = current.deviceStateAt
        }
        let owner = state.updatesWhileClosed == true ? state.userID : nil
        let response: ReportLocationDeviceStateResponse = try await client.mutation(
            "location:report_location_device_state",
            args: LocationWrite(request, ownerID: owner, coupleID: state.coupleID)
        )
        return response.updatesWhileClosed
    }

    private func currentChoice(in coupleID: UUID) async throws -> ServerSharingChoice {
        let choice: ServerSharingChoice? = try await client.query("location:get_own_location_sharing")
        guard let choice, choice.coupleID == coupleID else { throw ContentProtectionError.wrongContext }
        return choice
    }
}

extension LiveLocationGateway: PaywallLocationSharingGateway {
    func ownLocationSharing() async throws -> OwnLocationSharing? {
        try await PaeoniaSignedIn.require(isSignedIn)
        return try await client.query("location:get_own_location_sharing")
    }

    func turnOffLocationSharing(coupleID: UUID, operation: SyncClientOperation) async throws {
        _ = try await updateLocationSharingPreference(
            ownerUserID: nil,
            payload: LocationSharingOperationPayload(
                coupleID: coupleID,
                isEnabled: false,
                consentVersion: nil,
                source: .settingsToggle,
                pausedUntil: nil
            ),
            operation: operation
        )
    }
}

nonisolated struct LocationSharingOperationPayload: Codable, Equatable, Sendable {
    let coupleID: UUID
    let isEnabled: Bool
    let consentVersion: String?
    let source: LocationSharingSource
    /// Sharing is on but paused until this time. `nil` is not paused.
    var pausedUntil: Date?
    /// What the person saw when they tapped. 1.1 and earlier queued choices without it.
    var seen: SeenSharingChoice?
}

/// The outbox holds a reference. Its operation ID must still own the map's current snapshot.
/// Older queued payloads also have this field, so their extra coordinates can be discarded.
nonisolated struct LatestLocationReference: Codable, Sendable {
    let coupleID: UUID
}

nonisolated struct LatestPartnerLocationOperationPayload: Codable, Equatable, Sendable {
    let coupleID: UUID
    let latitude: Double
    let longitude: Double
    let accuracyMeters: Double?
    let capturedAt: Date
    let source: LocationSharingSource

    init(
        coupleID: UUID,
        location: LocationPoint,
        source: LocationSharingSource
    ) {
        self.coupleID = coupleID
        latitude = location.latitude
        longitude = location.longitude
        accuracyMeters = location.accuracyMeters
        capturedAt = location.capturedAt
        self.source = source
    }
}

nonisolated struct LocationSharingPreferenceUpdateResponse: Decodable, Equatable, Sendable {
    let coupleID: UUID
    let userID: UUID
    let isEnabled: Bool
    let enabledAt: Date?
    let disabledAt: Date?
    var pausedUntil: Date?
    var choiceAt: String?
    let updatedAt: Date
    /// No other phone's choice came between this one and the one it was based on. Not from the server.
    var followsSeenChoice = true

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case userID = "user_id"
        case isEnabled = "is_enabled"
        case enabledAt = "enabled_at"
        case disabledAt = "disabled_at"
        case pausedUntil = "paused_until"
        case choiceAt = "choice_at"
        case updatedAt = "updated_at"
    }
}

nonisolated struct LatestPartnerLocationUpdateResponse: Decodable, Equatable, Sendable {
    let coupleID: UUID
    let userID: UUID
    let latitude: Double
    let longitude: Double
    let accuracyMeters: Double?
    let capturedAt: Date
    let receivedAt: Date
    let updatedAt: Date
    var clientOperationID: UUID?
    /// Computed by the authenticated response transform. Never taken from the server.
    var meetingConfirmation: [String: String]?

    var point: LocationPoint {
        LocationPoint(
            latitude: latitude, longitude: longitude, accuracyMeters: accuracyMeters,
            capturedAt: capturedAt, updatedAt: updatedAt
        )
    }

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "client_operation_id"
        case meetingConfirmation = "meeting_confirmation"
        case coupleID = "couple_id"
        case userID = "user_id"
        case latitude
        case longitude
        case accuracyMeters = "accuracy_m"
        case capturedAt = "captured_at"
        case receivedAt = "received_at"
        case updatedAt = "updated_at"
    }
}

nonisolated struct UpdateLocationSharingPreferenceRequest: Encodable {
    let coupleID: UUID
    let isEnabled: Bool
    let consentVersion: String?
    let source: String
    let pausedUntil: Date?
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    var localCreatedAt: Date
    var expectedChoiceAt: String?

    init(payload: LocationSharingOperationPayload, operation: SyncClientOperation) {
        coupleID = payload.coupleID
        isEnabled = payload.isEnabled
        consentVersion = payload.consentVersion
        source = payload.source.rawValue
        pausedUntil = payload.pausedUntil
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
        case isEnabled = "p_is_enabled"
        case expectedChoiceAt = "p_expected_choice_at"
        case consentVersion = "p_consent_version"
        case source = "p_source"
        case pausedUntil = "p_paused_until"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(coupleID, forKey: .coupleID)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(expectedChoiceAt, forKey: .expectedChoiceAt)
        if let consentVersion {
            try container.encode(consentVersion, forKey: .consentVersion)
        } else {
            try container.encodeNil(forKey: .consentVersion)
        }
        try container.encode(source, forKey: .source)
        if let pausedUntil {
            try container.encode(pausedUntil, forKey: .pausedUntil)
        } else {
            try container.encodeNil(forKey: .pausedUntil)
        }
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}

nonisolated struct UpdateLatestPartnerLocationRequest: Encodable {
    let coupleID: UUID
    let latitude: Double
    let longitude: Double
    let accuracyMeters: Double?
    let capturedAt: Date
    let source: String
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: LatestPartnerLocationOperationPayload, operation: SyncClientOperation) {
        coupleID = payload.coupleID
        latitude = payload.latitude
        longitude = payload.longitude
        accuracyMeters = payload.accuracyMeters
        capturedAt = payload.capturedAt
        source = payload.source.rawValue
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
        case latitude = "p_latitude"
        case longitude = "p_longitude"
        case accuracyMeters = "p_accuracy_m"
        case capturedAt = "p_captured_at"
        case source = "p_source"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(coupleID, forKey: .coupleID)
        try container.encode(latitude, forKey: .latitude)
        try container.encode(longitude, forKey: .longitude)
        if let accuracyMeters {
            try container.encode(accuracyMeters, forKey: .accuracyMeters)
        } else {
            try container.encodeNil(forKey: .accuracyMeters)
        }
        try container.encode(capturedAt, forKey: .capturedAt)
        try container.encode(source, forKey: .source)
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}

nonisolated struct PartnerLocationVisibility: Decodable, Equatable, Sendable {
    let coupleID: UUID
    let viewerUserID: UUID
    let partnerUserID: UUID?
    let visibilityState: String
    let viewerSharingEnabled: Bool
    let partnerSharingEnabled: Bool
    let partnerLocationLatitude: Double?
    let partnerLocationLongitude: Double?
    let partnerLocationAccuracyMeters: Double?
    let partnerLocationCapturedAt: Date?
    let partnerLocationIsStale: Bool
    var viewerPausedUntil: Date?
    var viewerChoiceAt: String?
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case viewerUserID = "viewer_user_id"
        case partnerUserID = "partner_user_id"
        case visibilityState = "visibility_state"
        case viewerSharingEnabled = "viewer_sharing_enabled"
        case partnerSharingEnabled = "partner_sharing_enabled"
        case partnerLocationLatitude = "partner_location_latitude"
        case partnerLocationLongitude = "partner_location_longitude"
        case partnerLocationAccuracyMeters = "partner_location_accuracy_m"
        case partnerLocationCapturedAt = "partner_location_captured_at"
        case partnerLocationIsStale = "partner_location_is_stale"
        case viewerPausedUntil = "viewer_paused_until"
        case viewerChoiceAt = "viewer_choice_at"
        case updatedAt = "updated_at"
    }

    func snapshot(ownerUserID: UUID, refreshedAt: Date) -> LocationVisibilitySnapshot {
        LocationVisibilitySnapshot(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            viewerUserID: viewerUserID,
            partnerUserID: partnerUserID,
            visibilityState: PartnerLocationVisibilityState(rawValue: visibilityState),
            viewerSharingEnabled: viewerSharingEnabled,
            partnerSharingEnabled: partnerSharingEnabled,
            partnerLocation: partnerLocation,
            partnerLocationIsStale: partnerLocationIsStale,
            updatedAt: updatedAt,
            refreshedAt: refreshedAt,
            viewerPausedUntil: viewerPausedUntil,
            viewerChoiceVersion: viewerChoiceAt
        )
    }

    private var partnerLocation: LocationPoint? {
        guard let partnerLocationLatitude,
              let partnerLocationLongitude,
              let partnerLocationCapturedAt
        else {
            return nil
        }

        return LocationPoint(
            latitude: partnerLocationLatitude,
            longitude: partnerLocationLongitude,
            accuracyMeters: partnerLocationAccuracyMeters,
            capturedAt: partnerLocationCapturedAt,
            updatedAt: updatedAt
        )
    }
}
