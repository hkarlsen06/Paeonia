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
        VStack(alignment: .leading, spacing: 0) {
            Label {
                Text(.widgetLockScreenDaysTogetherCounterTitle)
            } icon: {
                Image(systemName: "heart.fill")
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .widgetAccentable()
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(model.days.formatted())
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.6)
                Text(.widgetLockScreenDaysTogetherUnit(count: model.days))
                    .font(.system(size: 15, weight: .medium, design: .rounded))
            }
            .lineLimit(1)
            Text(Calendar.current.startOfDay(for: entry.date), style: .timer)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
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
