#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

struct DaysTogetherLockScreenView: View {
    @Environment(\.widgetFamily) private var family

    let entry: LockScreenEntry

    private var model: LockScreenDaysTogether? {
        LockScreenDaysTogether(startedOn: entry.snapshot?.startedOn, now: entry.date, calendar: .current)
    }

    var body: some View {
        if let model {
            switch family {
            case .accessoryInline:
                Label { Text(.widgetLockScreenDaysTogetherInline(model.days)) } icon: {
                    Image(systemName: "heart.fill")
                }
            case .accessoryRectangular:
                counter(model)
            default:
                ring(model)
            }
        } else {
            LockScreenUnavailableView(symbol: "heart", title: .widgetLockScreenDaysTogetherName)
        }
    }

    /// The wide widget counts on: the days, then the hours, minutes and seconds since midnight, which
    /// iOS ticks every second without a reload. The midnight entry moves the days on and starts the
    /// clock again, so the two together are the time since the start day began.
    private func counter(_ model: LockScreenDaysTogether) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
                Text(.widgetLockScreenDaysTogetherCounterTitle)
            }
            .font(.system(size: 13, weight: .semibold))
            .widgetAccentable()
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(model.days.formatted())
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.75)
                Text(.widgetLockScreenDaysTogetherUnit(count: model.days))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            .lineLimit(1)
            // A timer text asks for far more width than it shows. Unbounded, it widens the stack past
            // the widget, which then centres it and cuts off both edges.
            Text(Calendar.current.startOfDay(for: entry.date), style: .timer)
                .font(.system(size: 15, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func ring(_ model: LockScreenDaysTogether) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            Gauge(value: model.progress) {
                Text(.widgetLockScreenDaysTogetherName)
            } currentValueLabel: {
                VStack(spacing: 0) {
                    Text(model.days.formatted())
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Text(.widgetLockScreenDaysTogetherUnit(count: model.days))
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
        }
    }
}
#endif
