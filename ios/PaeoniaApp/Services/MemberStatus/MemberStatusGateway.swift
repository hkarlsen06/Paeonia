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
    /// Nil when their last update belongs to a sharing period this device cannot open.
    var partnerTalkStatus: TalkStatus? = .free
    /// The partner has Paeonia open. False while either of the two hides it ("Show when I'm here").
    var partnerInApp = false
    /// When the partner last left Paeonia, nil while they have it open, hide it, or never left it.
    var partnerLastInAppAt: Date?
    /// Present only while both share and this person has not paused. Coordinates stay out of the status model.
    var weatherFixID: UUID?
}

/// The `memberStatus:*` functions.
nonisolated protocol MemberStatusGateway: Sendable {
    /// Whether the person shares their battery. False means the server keeps none of it.
    func reportBattery(_ report: OwnBatteryReport) async throws -> Bool
    /// Asks for a fresh battery reading when the last one is old. It arrives through `readings()`.
    func refreshPartnerStatus() async throws
    func weather(for fixID: UUID) async throws -> LockScreenSnapshot.Weather?
    /// "Share my battery". Returns the setting the server saved.
    func setSharesBattery(_ shares: Bool) async throws -> Bool
    /// Shows the person as busy or free. Returns the status the server kept, which is the newer
    /// one when this change was made before it.
    func setTalkStatus(_ change: TalkStatusChange) async throws -> TalkStatus
    /// Every reading of the partner status query. Nil while the subscription is down.
    func readings() -> AsyncStream<PartnerStatusReading?>
}

nonisolated extension MemberStatusGateway {
    /// Offline scenarios carry their own fixtures and make no WeatherKit requests.
    func weather(for _: UUID) -> LockScreenSnapshot.Weather? { nil }
}

nonisolated struct LiveMemberStatusGateway: MemberStatusGateway {
    let client: PaeoniaConvexClient
    var isSignedIn: PaeoniaSignedInCheck = PaeoniaSignedIn.live

    func reportBattery(_ report: OwnBatteryReport) async throws -> Bool {
        try await PaeoniaSignedIn.require(isSignedIn)
        let identity = try client.encryption.requireIdentity()
        let row: BatteryReportRow = try await client.mutation(
            "memberStatus:report_battery", args: LocationWrite(BatteryRequest(report), identity: identity))
        return row.sharesBattery
    }

    func refreshPartnerStatus() async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation("memberStatus:refresh_partner_status")
    }

    func setSharesBattery(_ shares: Bool) async throws -> Bool {
        try await PaeoniaSignedIn.require(isSignedIn)
        var request = SetSharesBatteryRequest(shares: shares)
        let identity = shares ? try client.encryption.requireIdentity() : nil
        if let identity {
            request.choiceAt = Date()
            let prior: BatteryChoice = try await client.query("memberStatus:get_battery_choice")
            guard try client.encryption.requireIdentity() == identity else { throw ContentProtectionError.wrongContext }
            request.expectedChoiceAt = prior.choiceAt
        }
        let row: BatteryReportRow = try await client.mutation(
            "memberStatus:set_shares_battery", args: LocationWrite(request, identity: identity))
        return row.sharesBattery
    }

    func setTalkStatus(_ change: TalkStatusChange) async throws -> TalkStatus {
        try await PaeoniaSignedIn.require(isSignedIn)
        // The server cannot see whether a manual override is still active. Resolve it here
        // and only replace the exact version we examined. A concurrent change retries in the outbox.
        let identity = try client.encryption.requireIdentity()
        let stored: StoredTalkStatus = try await client.query("memberStatus:get_own_talk_status")
        guard try identity == client.encryption.requireIdentity() else { throw ContentProtectionError.wrongContext }
        if stored.keepsStatus(over: change, now: .now) { return stored.status }
        return try await client.mutation(
            "memberStatus:set_talk_status",
            args: LocationWrite(TalkStatusRequest(change, previous: stored.setAt), identity: identity)
        )
    }

    func readings() -> AsyncStream<PartnerStatusReading?> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(
                    transport: ConvexLiveTransport(connection: .shared), encryption: client.encryption
                )
                defer { continuation.finish() }
                guard PaeoniaLocalStore.isReadable else {
                    continuation.yield(nil)
                    return
                }
                let access = PartnerWeatherAccess(
                    store: SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container),
                    encryption: client.encryption
                ) { continuation.yield($0) }
                let changes = LocalStoreChanges.changes(in: .locationVisibility)
                let watcher = Task {
                    for await change in changes { await access.refresh(owner: change.ownerUserID) }
                }
                defer { watcher.cancel() }
                for await result in live.subscribe("memberStatus:get_partner_status", as: PartnerStatusRow.self) {
                    switch result {
                    case let .value(row):
                        await access.receive(row.reading, owner: row.ownerID, couple: row.coupleID)
                    case .failure: access.clear()
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A build without a backend: nothing is ever sent or shown.
nonisolated struct UnavailableMemberStatusGateway: MemberStatusGateway {
    struct Unavailable: Error {}

    func reportBattery(_: OwnBatteryReport) throws -> Bool {
        throw Unavailable()
    }

    func refreshPartnerStatus() throws {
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

nonisolated private struct BatteryChoice: Decodable {
    let choiceAt: String?

    enum CodingKeys: String, CodingKey {
        case choiceAt = "choice_at"
    }
}

nonisolated private struct SetSharesBatteryRequest: Encodable {
    let shares: Bool
    var choiceAt: Date?
    var expectedChoiceAt: String?

    enum CodingKeys: String, CodingKey {
        case shares = "p_shares"
        case choiceAt = "p_choice_at"
        case expectedChoiceAt = "p_expected_choice_at"
    }
}

nonisolated struct StoredTalkStatus: Decodable {
    var busy: Bool
    var busyUntil: Date?
    var setAt: Date?
    var source: TalkStatusChange.Source?

    var status: TalkStatus { TalkStatus(busy: busy, busyUntil: busyUntil) }

    func keepsStatus(over change: TalkStatusChange, now: Date) -> Bool {
        if let setAt, setAt >= change.setAt { return true }
        return change.source == .focus && source == .manual && status.isBusy(at: now)
    }

    enum CodingKeys: String, CodingKey {
        case busy, source
        case setAt = "set_at"
        case busyUntil = "busy_until"
    }
}

nonisolated private struct TalkStatusRequest: Encodable {
    let busy: Bool
    let until: Date?
    let source: String
    let setAt: Date
    let previous: Date?

    init(_ change: TalkStatusChange, previous: Date?) {
        busy = change.busy
        until = change.until
        source = change.source.rawValue
        setAt = change.setAt
        self.previous = previous
    }

    enum CodingKeys: String, CodingKey {
        case busy = "p_busy"
        case until = "p_until"
        case source = "p_source"
        case setAt = "p_set_at"
        case previous = "p_expected_set_at"
    }
}

nonisolated private struct BatteryReportRow: Decodable {
    let sharesBattery: Bool

    enum CodingKeys: String, CodingKey {
        case sharesBattery = "shares_battery"
    }
}

nonisolated private struct PartnerStatusRow: Decodable {
    struct Partner: Decodable {
        let battery: LockScreenSnapshot.Battery?
        let weather: LockScreenSnapshot.Weather?
        let timeZoneID: String?
        let talkStatus: TalkStatus?
        let inApp: Bool
        let lastInAppAt: Date?
        let weatherFixID: UUID?

        enum CodingKeys: String, CodingKey {
            case weatherFixID = "weather_fix_id"
            case battery
            case weather
            case timeZoneID = "time_zone_id"
            case talkStatus = "talk_status"
            case inApp = "in_app"
            case lastInAppAt = "last_in_app_at"
        }
    }

    let ownerID: UUID
    let coupleID: UUID
    let sharesBattery: Bool
    let talkStatus: TalkStatus
    let partner: Partner?

    enum CodingKeys: String, CodingKey {
        case ownerID = "user_id"
        case coupleID = "couple_id"
        case sharesBattery = "shares_battery"
        case talkStatus = "talk_status"
        case partner
    }

    var reading: PartnerStatusReading {
        PartnerStatusReading(
            sharesBattery: sharesBattery, battery: partner?.battery, weather: partner?.weather,
            partnerTimeZoneID: partner?.timeZoneID, ownTalkStatus: talkStatus,
            partnerTalkStatus: partner?.talkStatus, partnerInApp: partner?.inApp ?? false,
            partnerLastInAppAt: partner?.lastInAppAt, weatherFixID: partner?.weatherFixID
        )
    }
}
