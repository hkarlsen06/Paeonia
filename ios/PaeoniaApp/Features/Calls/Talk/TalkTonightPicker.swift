import SwiftUI

/// Picks the time for a "Tonight" answer on the person's own clock. It suggests a time from their
/// own evening only, so nothing about the asker's night shows.
struct TalkTonightPicker: View {
    let onSend: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var time = TalkTonight.suggestion(after: .now, calendar: .current)

    var body: some View {
        NavigationStack {
            DatePicker(selection: $time, displayedComponents: .hourAndMinute) {
                Text(.callsTalkTonightTitle)
            }
            .datePickerStyle(.wheel)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .padding(PaeoniaSpacing.space16)
            .navigationTitle(Text(.callsTalkTonightTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(.commonCancel)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        onSend(TalkTonight.next(time, after: .now, calendar: .current))
                    } label: {
                        Text(.callsTalkTonightSend)
                    }
                    .accessibilityIdentifier("calls.talk.tonight.send")
                }
            }
        }
        .presentationDetents([.medium])
        .presentationBackground(.paeoniaBackgroundPrimary)
    }
}

/// The times a "Tonight" answer offers, on the person's own clock.
nonisolated enum TalkTonight {
    /// 20:00 today before the evening starts, otherwise the next half hour at least 30 minutes out.
    static func suggestion(after now: Date, calendar: Calendar) -> Date {
        let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now) ?? now
        if calendar.component(.hour, from: now) < 19 { return evening }
        let soon = now.addingTimeInterval(30 * 60)
        let minute = calendar.component(.minute, from: soon)
        let rounded = calendar.date(byAdding: .minute, value: (30 - minute % 30) % 30, to: soon) ?? soon
        return calendar.date(bySetting: .second, value: 0, of: rounded) ?? rounded
    }

    /// The first moment after `now` that shows the hour and minute of `time`: today, or tomorrow
    /// when that time has passed today.
    static func next(_ time: Date, after now: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.nextDate(
            after: now, matching: DateComponents(hour: parts.hour, minute: parts.minute, second: 0),
            matchingPolicy: .nextTime
        ) ?? time
    }
}
