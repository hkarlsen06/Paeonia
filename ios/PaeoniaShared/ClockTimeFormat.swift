import Foundation

extension FormatStyle where Self == Date.FormatStyle {
    /// A time as the phone's own clock writes it, such as "08:12" or "8:12 AM", after the date when
    /// there is one. `time: .shortened` alone writes "8:12" on the 24-hour clock.
    package nonisolated static func clock(date: Date.FormatStyle.DateStyle = .omitted) -> Self {
        Self(date: date, time: .shortened).hour().minute()
    }
}
