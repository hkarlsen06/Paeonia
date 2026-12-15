import CoreLocation
import Foundation
import WeatherKit

nonisolated extension LiveMemberStatusGateway {
    /// This route rechecks both sharing choices, pauses, freshness and the latest revision.
    /// LocationProtection verifies the partner and rounds to two decimals before decoding.
    func weather(for fixID: UUID) async throws -> LockScreenSnapshot.Weather? {
        try await PaeoniaSignedIn.require(isSignedIn)
        let identity = try client.encryption.requireIdentity()
        guard PaeoniaLocalStore.isReadable else { return nil }
        let store = SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container)
        return try await PartnerWeatherPoint.read(for: fixID) {
            guard try await store.allowsPartnerWeather(for: identity),
                  try identity == client.encryption.requireIdentity() else { return nil }
            let point: PartnerWeatherPoint? = try await client.mutation(
                "memberStatus:weather_position", args: ["p_fix_id": fixID.uuidString]
            )
            guard try await store.allowsPartnerWeather(for: identity),
                  try identity == client.encryption.requireIdentity() else { return nil }
            return point
        } lookup: { point in
            let current = try await WeatherService.shared.weather(
                for: CLLocation(latitude: point.latitude, longitude: point.longitude), including: .current
            )
            return LockScreenSnapshot.Weather(
                temperatureC: (current.temperature.converted(to: .celsius).value * 10).rounded() / 10,
                condition: current.condition.rawValue, symbol: current.symbolName,
                isDaylight: current.isDaylight, reportedAt: current.date
            )
        }
    }
}

nonisolated struct PartnerWeatherPoint: Decodable, Sendable, Equatable {
    let operationID: UUID
    let latitude: Double
    let longitude: Double

    enum CodingKeys: String, CodingKey {
        case operationID = "client_operation_id"
        case latitude, longitude
    }

    /// A pause or a new fix can arrive while Apple is fetching the observation, even when the
    /// live subscription has not received the change yet. Do not publish an obsolete response.
    static func read(
        for fixID: UUID,
        authorize: () async throws -> Self?,
        lookup: (Self) async throws -> LockScreenSnapshot.Weather
    ) async throws -> LockScreenSnapshot.Weather? {
        guard let point = try await authorize(), point.operationID == fixID else { return nil }
        try Task.checkCancellation()
        let weather = try await lookup(point)
        try Task.checkCancellation()
        guard try await authorize() == point else { return nil }
        return weather
    }
}

extension LocationVisibilitySnapshotPersisting {
    /// The server may still show sharing as on while this phone is sending a pause or an opt-out.
    func allowsPartnerWeather(for identity: EncryptionIdentity) async throws -> Bool {
        guard let partner = identity.partnerID, let row = try await localSharingSnapshot(for: identity) else {
            return false
        }
        return row.partnerUserID == partner && row.partnerSharingEnabled
            && row.viewerPausedUntil == nil && row.visibilityState == .visible
    }
}

/// Location and member status arrive on separate subscriptions. Follow the local sharing choice
/// too, so a pending opt-out hides weather and a map arriving second starts the first lookup.
@MainActor
final class PartnerWeatherAccess {
    private let store: any LocationVisibilitySnapshotPersisting
    private let encryption: PaeoniaEncryption
    private let publish: (PartnerStatusReading?) -> Void
    private var latest: (PartnerStatusReading, EncryptionIdentity)?
    private var revision = UUID()

    init(
        store: any LocationVisibilitySnapshotPersisting,
        encryption: PaeoniaEncryption,
        publish: @escaping (PartnerStatusReading?) -> Void
    ) {
        self.store = store
        self.encryption = encryption
        self.publish = publish
    }

    func receive(_ value: PartnerStatusReading, owner: UUID, couple: UUID) async {
        guard let me = try? encryption.requireIdentity(), me.userID == owner, me.coupleID == couple else {
            clear()
            return
        }
        latest = (value, me)
        await refresh(owner: owner)
    }

    func clear() {
        revision = UUID()
        latest = nil
        publish(nil)
    }

    func refresh(owner: UUID?) async {
        guard let (reading, me) = latest, owner == nil || owner == me.userID else { return }
        let ticket = UUID()
        revision = ticket
        var visible = reading
        if reading.weatherFixID != nil, (try? await store.allowsPartnerWeather(for: me)) != true {
            visible.weatherFixID = nil
            visible.weather = nil
        }
        guard revision == ticket, !Task.isCancelled else { return }
        guard (try? encryption.requireIdentity()) == me else {
            clear()
            return
        }
        publish(visible)
    }
}
