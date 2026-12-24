import Foundation

/// What the Lock Screen and Home Screen widgets show, as `widget:get_lock_screen_state` returns it.
/// Dates named `*_on` are calendar days. Everything else is a moment in time.
nonisolated struct LockScreenSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    var coupleID: UUID?
    var partner: Partner?
    var startedOn: LockScreenCalendarDate?
    /// Every countdown and both birthdays, for the Lock Screen and Home Screen countdown widgets.
    var dates: Dates
    var distance: Distance?
    var coupleDay: CoupleDay?
    var streak: Streak?
    var dailyQuestion: DailyQuestion?
    var games: Games
    /// The partner's battery, while they share it (`LockScreenBattery`).
    var battery: Battery?
    /// The weather where the partner is, while both partners share their location (`LockScreenWeather`).
    var weather: Weather?

    /// Deadlines from the local projection, never encoded into the shared server cache.
    var privateDetailsExpireAt: Date?
    var datesExpireAt: Date?
    /// When `knowsDates` runs out, long before the dates do.
    var knowsDatesUntil: Date?
    var locationExpiresAt: Date?
    /// What the local projection knows, never encoded either. False also when it is missing or too old.
    /// While `knowsDates` is false, empty `dates` or `startedOn` can belong to a couple who has added them,
    /// so a widget asks to open Paeonia and never to add a date.
    var knowsDates = false
    var isLocationOff = false
    var needsLocationAccess = false
    var isBatteryOff = false

    /// The partner's clock. It has no name: the widgets call the partner they, them and their.
    struct Partner: Codable, Equatable, Sendable {
        var timeZoneID: String?

        enum CodingKeys: String, CodingKey {
            case timeZoneID = "time_zone_id"
        }
    }

    /// The couple's dates as stored. The widget works out the next time each one
    /// comes round from the phone's calendar (`LockScreenDates`).
    struct Dates: Codable, Equatable, Sendable {
        var countdowns: [DatedCountdown]
        var birthdays: [Birthday]
        /// The visits that are not over. The widgets count down to the first day of the next one.
        var visits: [DatedVisit] = []

        var isEmpty: Bool { countdowns.isEmpty && birthdays.isEmpty && visits.isEmpty }
    }

    struct DatedVisit: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var startDate: LockScreenCalendarDate
        var endDate: LockScreenCalendarDate
        /// When it was planned. The Lock Screen progress bar starts here.
        var createdAt: Date

        enum CodingKeys: String, CodingKey {
            case id
            case startDate = "start_date"
            case endDate = "end_date"
            case createdAt = "created_at"
        }
    }

    struct DatedCountdown: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        /// The day it counts down to. For a repeating countdown, the day it was first made for.
        var targetDate: LockScreenCalendarDate
        /// Nil for a one-off countdown.
        var repeats: CountdownRepeat?
        /// When it was made. The Lock Screen progress bar starts here for a one-off
        /// countdown and for the first occurrence of a repeating one.
        var createdAt: Date

        enum CodingKeys: String, CodingKey {
            case id
            case title
            case targetDate = "target_date"
            case repeats
            case createdAt = "created_at"
        }
    }

    struct Birthday: Codable, Equatable, Sendable {
        /// True for the person who owns this phone.
        var isMine: Bool
        /// The day they were born. Only the month and day are used.
        var birthday: LockScreenCalendarDate

        enum CodingKeys: String, CodingKey {
            case isMine = "is_mine"
            case birthday
        }
    }

    struct Distance: Codable, Equatable, Sendable {
        var meters: Double
        var asOf: Date

        enum CodingKeys: String, CodingKey {
            case meters
            case asOf = "as_of"
        }
    }

    /// The couple's current day. Day-based flags below reset when `endsAt` passes.
    struct CoupleDay: Codable, Equatable, Sendable {
        var localDate: String
        var startsAt: Date
        var endsAt: Date

        enum CodingKeys: String, CodingKey {
            case localDate = "local_date"
            case startsAt = "starts_at"
            case endsAt = "ends_at"
        }
    }

    struct Streak: Codable, Equatable, Sendable {
        var currentCount: Int
        var meActiveToday: Bool
        var partnerActiveToday: Bool

        enum CodingKeys: String, CodingKey {
            case currentCount = "current_count"
            case meActiveToday = "me_active_today"
            case partnerActiveToday = "partner_active_today"
        }
    }

    struct DailyQuestion: Codable, Equatable, Sendable {
        var meAnswered: Bool
        var partnerAnswered: Bool

        enum CodingKeys: String, CodingKey {
            case meAnswered = "me_answered"
            case partnerAnswered = "partner_answered"
        }
    }

    struct Battery: Codable, Equatable, Sendable {
        /// Whole percent, 0 to 100.
        var level: Int
        /// Charging, or full while plugged in.
        var charging: Bool
        var reportedAt: Date

        enum CodingKeys: String, CodingKey {
            case level
            case charging
            case reportedAt = "reported_at"
        }
    }

    struct Weather: Codable, Equatable, Sendable {
        var temperatureC: Double
        /// A WeatherKit `WeatherCondition` raw value, such as `mostlyCloudy`.
        var condition: String
        /// An SF Symbol name from WeatherKit.
        var symbol: String
        var isDaylight: Bool
        /// When WeatherKit says the weather was current.
        var reportedAt: Date

        enum CodingKeys: String, CodingKey {
            case temperatureC = "temperature_c"
            case condition
            case symbol
            case isDaylight = "is_daylight"
            case reportedAt = "reported_at"
        }
    }

    struct Games: Codable, Equatable, Sendable {
        var myTurnCount: Int
        /// The game's `GameKind` raw value, such as `draw_and_guess`.
        var firstMyTurnKind: String?

        enum CodingKeys: String, CodingKey {
            case myTurnCount = "my_turn_count"
            case firstMyTurnKind = "first_my_turn_kind"
        }
    }

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case coupleID = "couple_id"
        case partner
        case startedOn = "started_on"
        case dates
        case distance
        case coupleDay = "couple_day"
        case streak
        case dailyQuestion = "daily_question"
        case games
        case battery
        case weather
    }

    /// Reads the server's JSON. Timestamps may or may not carry fractional seconds.
    static func decode(_ data: Data) throws -> Self {
        try PaeoniaConvexClient.decoder.decode(Self.self, from: data)
    }

    /// False once the couple's day in the snapshot has ended. Flags such as
    /// "active today" and "answered" then no longer describe the new day.
    func isInCoupleDay(at date: Date) -> Bool {
        coupleDay.map { date < $0.endsAt } ?? true
    }
}

/// The arguments of `widget:get_lock_screen_state`. Convex queries cannot read
/// the clock, so the phone sends its time, rounded down to the whole minute.
nonisolated struct LockScreenStateRequest: Encodable, Equatable, Sendable {
    let now: Date

    init(now: Date) {
        self.now = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    enum CodingKeys: String, CodingKey {
        case now = "p_now"
    }
}

/// The file in the App Group that holds the last snapshot for the widgets.
nonisolated struct LockScreenCache: Codable, Equatable, Sendable {
    /// Relative to the App Group container.
    static let relativePath = "Widget/lock-screen.json"
    /// App Group defaults key. The app sets it before it reloads the widgets
    /// after a write, so a fetch that started earlier is not reused.
    static let invalidatedAtKey = "paeonia.lockScreen.invalidatedAt"

    var fetchedAt: Date
    var snapshot: LockScreenSnapshot

    enum CodingKeys: String, CodingKey {
        case fetchedAt = "fetched_at"
        case snapshot
    }

    func encoded() throws -> Data {
        try PaeoniaConvexClient.encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        try PaeoniaConvexClient.decoder.decode(Self.self, from: data)
    }
}

/// The Lock Screen widget kinds that read the snapshot. The app reloads these by kind.
nonisolated enum LockScreenWidgetKind {
    static let daysTogether = "PaeoniaDaysTogetherWidget"
    static let nextCountdown = "PaeoniaNextCountdownWidget"
    static let theirTime = "PaeoniaTheirTimeWidget"
    static let distance = "PaeoniaDistanceWidget"
    static let streak = "PaeoniaStreakWidget"
    static let dailyQuestion = "PaeoniaDailyQuestionWidget"
    static let yourMove = "PaeoniaYourMoveWidget"
    static let theirBattery = "PaeoniaTheirBatteryWidget"
    static let theirWeather = "PaeoniaTheirWeatherWidget"

    static let all = [
        daysTogether, nextCountdown, theirTime, distance, streak, dailyQuestion, yourMove, theirBattery, theirWeather,
    ]
}

/// The Home Screen widget kinds that read the same snapshot. The drawing widget
/// (`PaeoniaAppGroup.widgetKind`) has its own files.
nonisolated enum HomeScreenWidgetKind {
    static let daysTogether = "PaeoniaHomeDaysTogetherWidget"
    static let countdown = "PaeoniaHomeCountdownWidget"
    static let flower = "PaeoniaHomeFlowerWidget"
    static let streak = "PaeoniaHomeStreakWidget"
    static let dailyQuestion = "PaeoniaHomeDailyQuestionWidget"
    static let rightNow = "PaeoniaHomeRightNowWidget"

    static let all = [daysTogether, countdown, flower, streak, dailyQuestion, rightNow]
}

/// Every widget that reads the snapshot, on either screen. A reload, a push
/// token lookup or a privacy purge covers all of them.
nonisolated enum SnapshotWidgetKind {
    static let all = LockScreenWidgetKind.all + HomeScreenWidgetKind.all
}
