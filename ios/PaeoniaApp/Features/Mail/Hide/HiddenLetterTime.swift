import SwiftUI

/// The one line under the paper. It says until when the letter is secret, and a tap opens the wheel
/// under it.
struct HiddenLetterTime: View {
    let arrives: Date
    let partnerZone: TimeZone?
    let partnerName: String
    let range: ClosedRange<Date>
    /// What "tomorrow" is counted from.
    let now: Date
    @Binding var isPicking: Bool
    let onPick: (Date) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            line
            if isPicking {
                // Only another time is the author's pick, so opening the wheel picks nothing.
                let picked = Binding(get: { arrives }, set: { if $0 != arrives { onPick($0) } })
                DatePicker(selection: picked, in: range) {
                    Text(.goodbyeHideChangeTime)
                }
                .datePickerStyle(.wheel)
                .labelsHidden()
                // The wheel turns on the clock the line tells.
                .environment(\.timeZone, partnerZone ?? .current)
                .accessibilityIdentifier("mail.hide.wheel")
                .transition(.opacity)
            }
        }
    }

    private var line: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaSpacing.compactButtonHeight / 2, style: .continuous)
        // The largest text fills the line, so the arrow goes under it and the words stay centered.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return Button { isPicking.toggle() } label: {
            layout {
                Text(words)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .fontWeight(.semibold)
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .rotationEffect(.degrees(isPicking ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.body)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(.paeoniaSurfacePrimary, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityHint(Text(.goodbyeHideChangeTime))
        .accessibilityInputLabels([Text(.goodbyeHideChangeTime)])
        .accessibilityIdentifier("mail.hide.time")
    }

    /// The partner's day and time when their clock differs, since the letter arrives in their evening.
    private var words: LocalizedStringResource {
        let day = arrives.goodbyeDayName(from: now, in: partnerZone ?? .current)
        guard let partnerZone else { return .goodbyeHideSecretUntil(day, arrives.goodbyeTime()) }
        return .goodbyeHideSecretUntilTheirTime(day, arrives.goodbyeTime(in: partnerZone), partnerName)
    }
}

/// How a hidden letter's day is told, by the clock in the zone the line names.
nonisolated enum GoodbyeDay: Equatable {
    case laterToday
    case tonight
    case tomorrow
    /// "Sunday", for the next six days.
    case weekday
    /// "3 January", for later ones.
    case date

    /// It is another day in `zone` than in `here` for part of every day. "Tomorrow" could then mean
    /// either clock's, so the day gets its own name.
    init(of arrival: Date, from now: Date, in zone: TimeZone, here: TimeZone = .current) {
        var calendar = Calendar.current
        calendar.timeZone = zone
        let day = LockScreenCalendarDate(containing: arrival, in: calendar)
        let theirToday = LockScreenCalendarDate(containing: now, in: calendar)
        let hour = calendar.component(.hour, from: arrival)
        calendar.timeZone = here
        let today = LockScreenCalendarDate(containing: now, in: calendar)
        let days = theirToday.days(until: day)
        switch days {
        case 0 where today == theirToday: self = hour >= 18 ? .tonight : .laterToday
        case 1 where today == theirToday: self = .tomorrow
        default: self = days >= 0 && max(days, today.days(until: day)) < 7 ? .weekday : .date
        }
    }
}

extension Date {
    func goodbyeDayName(from now: Date = .now, in timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle.dateTime
        switch GoodbyeDay(of: self, from: now, in: timeZone) {
        case .laterToday: return String(localized: .goodbyeDayLaterToday)
        case .tonight: return String(localized: .goodbyeDayTonight)
        case .tomorrow: return String(localized: .goodbyeDayTomorrow)
        case .weekday: style = style.weekday(.wide)
        case .date: style = style.day().month(.wide)
        }
        style.timeZone = timeZone
        return formatted(style)
    }

    /// "21:15" in `timeZone`.
    func goodbyeTime(in timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = timeZone
        return formatted(style)
    }
}
