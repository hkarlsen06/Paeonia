import Foundation

/// A call the partners planned (`backend/convex/callPlans.ts`), as this person reads it. Its local
/// time, day and zone are on the clock of whoever saved it last, so they are nil for a plan the
/// partner saved while the partner's zone is hidden. `nextAt` is always there.
nonisolated struct CallPlan: Decodable, Equatable, Identifiable, Sendable {
    nonisolated enum Repeat: String, Decodable, Sendable {
        case weekly
        case once
    }

    let id: UUID
    let title: String?
    let repeats: Repeat
    let nextAt: Date?
    let lastOccurrenceAt: Date?
    let talkedOccurrenceAt: Date?
    let talkedSeconds: Int?
    /// Made by answering an ask to talk with a time.
    let fromAsk: Bool
    let savedByMe: Bool
    /// "HH:MM" on the saver's clock.
    let localTime: String?
    /// 0 for Sunday to 6 for Saturday, on the saver's clock.
    let weekday: Int?
    let timeZoneID: String?
    let revision: Int
    var unreadable: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "plan_id"
        case title
        case repeats = "repeat"
        case nextAt = "next_at"
        case lastOccurrenceAt = "last_occurrence_at"
        case talkedOccurrenceAt = "talked_occurrence_at"
        case talkedSeconds = "talked_seconds"
        case fromAsk = "from_ask"
        case savedByMe = "saved_by_me"
        case localTime = "local_time"
        case weekday
        case timeZoneID = "time_zone_id"
        case revision, unreadable
    }
}

/// One reading of `callPlans:get_call_plans`.
nonisolated struct CallPlansReading: Decodable, Equatable, Sendable {
    let plans: [CallPlan]
    /// The partner's zone while they share their location, for "(14:00 for Robin)".
    let partnerTimeZoneID: String?

    enum CodingKeys: String, CodingKey {
        case plans
        case partnerTimeZoneID = "partner_time_zone_id"
    }
}

/// What the Us tab says about a plan: "Sunday call · in 2 days · 20:00", with "(14:00 for Robin)"
/// while the partner's zone is shown, or "Talked · 42 min" after a call near its time.
nonisolated struct CallPlanLine: Equatable, Sendable {
    let title: String
    let detail: String
    /// The time on the partner's clock, nil while their zone is hidden.
    let partnerTime: String?
    /// The time the line is about, which Skip names.
    let occurrence: Date

    /// A time the plan just had stays on the line this long, so "Talked" shows after the call.
    static let recentWindow: TimeInterval = 3 * 3_600

    /// The line for `plan` at `now`. Nil when the plan has no time to show.
    static func make(
        _ plan: CallPlan, now: Date, calendar: Calendar, partnerTimeZone: TimeZone?, partnerName: String
    ) -> CallPlanLine? {
        let recent = plan.lastOccurrenceAt.flatMap { now.timeIntervalSince($0) < recentWindow ? $0 : nil }
        guard let occurrence = recent ?? plan.nextAt else { return nil }
        let title = plan.unreadable == true
            ? String(localized: .plansUnavailableHere)
            : plan.title ?? defaultTitle(plan, occurrence: occurrence, calendar: calendar)
        if let seconds = plan.talkedSeconds, plan.talkedOccurrenceAt == occurrence {
            return CallPlanLine(
                title: title, detail: String(localized: .callsPlanTalked(ThreadChatCall.length(seconds: seconds))),
                partnerTime: nil, occurrence: occurrence)
        }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        let time = occurrence.formatted(style)
        // The partner's clock shows only when it says something else than the person's own.
        let partnerTime = partnerTimeZone.flatMap { zone -> String? in
            var partnerStyle = Date.FormatStyle(date: .omitted, time: .shortened)
            partnerStyle.timeZone = zone
            let partnerClock = occurrence.formatted(partnerStyle)
            return partnerClock == time ? nil : String(localized: .callsPlanPartnerTime(partnerClock, partnerName))
        }
        return CallPlanLine(
            title: title, detail: "\(when(occurrence, now: now, calendar: calendar)) · \(time)",
            partnerTime: partnerTime, occurrence: occurrence)
    }

    /// "yesterday" for a time that just passed over midnight, "today", "tomorrow" or "in 2 days" on the person's own calendar.
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
        ).day ?? 0
        switch days {
        case ..<0: return String(localized: .callsPlanYesterday)
        case 0: return String(localized: .callsPlanToday)
        case 1: return String(localized: .callsPlanTomorrow)
        default: return String(localized: .callsPlanInDays(days))
        }
    }

    /// "Sunday call" for a weekly plan, on the person's own calendar, and "Call" for a one-off plan.
    static func defaultTitle(_ plan: CallPlan, occurrence: Date, calendar: Calendar) -> String {
        guard plan.repeats == .weekly else { return String(localized: .callsPlanOneOffTitle) }
        let weekday = calendar.standaloneWeekdaySymbols[calendar.component(.weekday, from: occurrence) - 1]
        return String(localized: .callsPlanWeeklyTitle(weekday))
    }
}
