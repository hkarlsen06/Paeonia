import Foundation

/// When something last happened, as a row on the Chats tab shows it: the time today,
/// "Yesterday", the weekday within the last week, and the date before that.
enum ChatRowTimestamp {
    static func text(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        if calendar.isDateInYesterday(date) {
            return String(localized: .dailyChatDateYesterday)
        }
        let today = calendar.startOfDay(for: .now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: today), date >= weekAgo, date < today {
            return date.formatted(.dateTime.weekday(.wide))
        }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
