import Foundation

/// What this phone reports about itself for the partner (`backend/convex/memberStatus.ts`).
nonisolated struct OwnBatteryReport: Equatable, Sendable {
    /// Whole percent, 0 to 100.
    let level: Int
    let isCharging: Bool
    let readAt: Date
    /// An iPad reports too, for someone without an iPhone. The server prefers the iPhone's reading.
    let isPad: Bool
}

nonisolated struct OwnWeatherReport: Equatable, Sendable {
    let temperatureC: Double
    /// WeatherKit's `WeatherCondition` raw value.
    let condition: String
    let symbolName: String
    let isDaylight: Bool
    /// WeatherKit's `asOf`.
    let asOf: Date
}

/// One reading of `memberStatus:get_partner_status`: this person's own "Share my battery", and the
/// partner's battery and weather as the server lets this person see them.
nonisolated struct PartnerStatusReading: Equatable, Sendable {
    var sharesBattery: Bool
    var battery: LockScreenSnapshot.Battery?
    var weather: LockScreenSnapshot.Weather?
    /// The partner's time zone, for their local time.
    var partnerTimeZoneID: String?
    /// This person's own free or busy.
    var ownTalkStatus: TalkStatus = .free
    /// The partner's free or busy, for the dot on their avatar and the question before a call.
    var partnerTalkStatus: TalkStatus = .free
}

/// The `memberStatus:*` functions.
nonisolated protocol MemberStatusGateway: Sendable {
    func reportBattery(_ report: OwnBatteryReport) async throws
    func reportWeather(_ report: OwnWeatherReport) async throws
    /// "Share my battery". Returns the setting the server saved.
    func setSharesBattery(_ shares: Bool) async throws -> Bool
    /// Shows the person as busy or free. Returns the status the server kept, which is the newer
    /// one when this change was made before it.
    func setTalkStatus(_ change: TalkStatusChange) async throws -> TalkStatus
    /// Every reading of the partner status query. Nil while the subscription is down.
    func readings() -> AsyncStream<PartnerStatusReading?>
}

nonisolated struct LiveMemberStatusGateway: MemberStatusGateway {
    let client: PaeoniaConvexClient
    var isSignedIn: PaeoniaSignedInCheck = PaeoniaSignedIn.live

    func reportBattery(_ report: OwnBatteryReport) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        let _: StoredRow = try await client.mutation("memberStatus:report_battery", args: BatteryRequest(report))
    }

    func reportWeather(_ report: OwnWeatherReport) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        let _: StoredRow = try await client.mutation("memberStatus:report_weather", args: WeatherRequest(report))
    }

    func setSharesBattery(_ shares: Bool) async throws -> Bool {
        let row: PartnerStatusRow = try await client.mutation(
            "memberStatus:set_shares_battery", args: SetSharesBatteryRequest(shares: shares))
        return row.sharesBattery
    }

    func setTalkStatus(_ change: TalkStatusChange) async throws -> TalkStatus {
        try await PaeoniaSignedIn.require(isSignedIn)
        return try await client.mutation("memberStatus:set_talk_status", args: TalkStatusRequest(change))
    }

    func readings() -> AsyncStream<PartnerStatusReading?> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
                for await result in live.subscribe("memberStatus:get_partner_status", as: PartnerStatusRow.self) {
                    switch result {
                    case let .value(row): continuation.yield(row.reading)
                    case .failure: continuation.yield(nil)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A build without a backend: nothing is ever sent or shown.
nonisolated struct UnavailableMemberStatusGateway: MemberStatusGateway {
    struct Unavailable: Error {}

    func reportBattery(_: OwnBatteryReport) throws {
        throw Unavailable()
    }

    func reportWeather(_: OwnWeatherReport) throws {
        throw Unavailable()
    }

    func setSharesBattery(_: Bool) throws -> Bool {
        throw Unavailable()
    }

    func setTalkStatus(_: TalkStatusChange) throws -> TalkStatus {
        throw Unavailable()
    }

    func readings() -> AsyncStream<PartnerStatusReading?> {
        AsyncStream { _ in }
    }
}

extension LiveMemberStatusGateway {
    static func make() -> any MemberStatusGateway {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return UnavailableMemberStatusGateway()
        }
        return LiveMemberStatusGateway(client: client)
    }
}

// MARK: - Wire format

nonisolated private struct BatteryRequest: Encodable {
    let level: Double
    let charging: Bool
    let reportedAt: Date
    let device: String

    init(_ report: OwnBatteryReport) {
        level = Double(report.level)
        charging = report.isCharging
        reportedAt = report.readAt
        device = report.isPad ? "pad" : "phone"
    }

    enum CodingKeys: String, CodingKey {
        case level = "p_level"
        case charging = "p_charging"
        case reportedAt = "p_reported_at"
        case device = "p_device"
    }
}

nonisolated private struct WeatherRequest: Encodable {
    let temperatureC: Double
    let condition: String
    let symbol: String
    let isDaylight: Bool
    let reportedAt: Date

    init(_ report: OwnWeatherReport) {
        temperatureC = report.temperatureC
        condition = report.condition
        symbol = report.symbolName
        isDaylight = report.isDaylight
        reportedAt = report.asOf
    }

    enum CodingKeys: String, CodingKey {
        case temperatureC = "p_temperature_c"
        case condition = "p_condition"
        case symbol = "p_symbol"
        case isDaylight = "p_is_daylight"
        case reportedAt = "p_reported_at"
    }
}

nonisolated private struct SetSharesBatteryRequest: Encodable {
    let shares: Bool

    enum CodingKeys: String, CodingKey {
        case shares = "p_shares"
    }
}

nonisolated private struct TalkStatusRequest: Encodable {
    let busy: Bool
    let until: String?
    let source: String
    let setAt: String

    init(_ change: TalkStatusChange) {
        busy = change.busy
        until = change.until?.formatted(.iso8601)
        source = change.source.rawValue
        setAt = change.setAt.formatted(.iso8601)
    }

    enum CodingKeys: String, CodingKey {
        case busy = "p_busy"
        case until = "p_until"
        case source = "p_source"
        case setAt = "p_set_at"
    }
}

nonisolated private struct StoredRow: Decodable {
    let stored: Bool
}

nonisolated private struct PartnerStatusRow: Decodable {
    struct Partner: Decodable {
        let battery: LockScreenSnapshot.Battery?
        let weather: LockScreenSnapshot.Weather?
        let timeZoneID: String?
        let talkStatus: TalkStatus

        enum CodingKeys: String, CodingKey {
            case battery
            case weather
            case timeZoneID = "time_zone_id"
            case talkStatus = "talk_status"
        }
    }

    let sharesBattery: Bool
    let talkStatus: TalkStatus
    let partner: Partner?

    enum CodingKeys: String, CodingKey {
        case sharesBattery = "shares_battery"
        case talkStatus = "talk_status"
        case partner
    }

    var reading: PartnerStatusReading {
        PartnerStatusReading(
            sharesBattery: sharesBattery, battery: partner?.battery, weather: partner?.weather,
            partnerTimeZoneID: partner?.timeZoneID, ownTalkStatus: talkStatus,
            partnerTalkStatus: partner?.talkStatus ?? .free
        )
    }
}
