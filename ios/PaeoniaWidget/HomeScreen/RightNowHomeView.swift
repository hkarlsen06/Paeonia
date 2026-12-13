#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

/// "Right now" on the Home Screen: the partner's name and local time, and the weather where they are,
/// their battery and how far apart the couple is. A value that is not shared or too old shows a dash.
/// While it shows a temperature, it also shows Apple's Weather mark.
struct RightNowHomeView: View {
    @Environment(\.widgetFamily) private var family

    let entry: LockScreenEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            content(snapshot)
                .widgetURL(LockScreenURL.us)
        } else {
            HomeWidgetUnavailableView(
                symbol: "person.crop.circle", title: .widgetHomeRightNowName, message: .widgetPlaceholderAction
            )
        }
    }

    @ViewBuilder
    private func content(_ snapshot: LockScreenSnapshot) -> some View {
        let clock = LockScreenPartnerClock(timeZoneID: snapshot.partner?.timeZoneID)
        let timeText = clock?.timeText(at: entry.date) ?? "–"
        if family == .systemSmall {
            smallContent(snapshot, time: timeText)
        } else {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    HomeWidgetHeader(symbol: "clock", title: Text(verbatim: snapshot.partnerFirstName))
                    Spacer(minLength: 0)
                    Text(verbatim: timeText)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.paeoniaWidgetTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 8) {
                    Spacer(minLength: 0)
                    weather(snapshot)
                    battery(snapshot)
                    distance(snapshot)
                    weatherMark(snapshot)
                    Spacer(minLength: 0)
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    private func smallContent(_ snapshot: LockScreenSnapshot, time: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeWidgetHeader(symbol: "clock", title: Text(verbatim: snapshot.partnerFirstName))
            Spacer(minLength: 0)
            HomeWidgetHeroText(text: time)
            Spacer(minLength: 6)
            // Two values share a small widget's width, so they sit closer and use a smaller font.
            HStack(spacing: 8) {
                weather(snapshot)
                battery(snapshot)
            }
            .font(.footnote.weight(.semibold))
            .labelIconToTitleSpacing(4)
            weatherMark(snapshot)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func weather(_ snapshot: LockScreenSnapshot) -> some View {
        switch LockScreenWeather(snapshot.weather, now: entry.date) {
        case let .current(temperature, symbol, _):
            value(LockScreenWeather.temperatureText(celsius: temperature, locale: .current), symbol: symbol)
        case .tooOld:
            missing(symbol: "cloud", reason: .widgetLockScreenTheirWeatherTooOld)
        case .notShared:
            missing(symbol: "cloud", reason: .widgetLockScreenTheirWeatherNotShared)
        }
    }

    /// Apple's Weather mark, which WeatherKit requires wherever its data shows, only while a
    /// temperature does.
    @ViewBuilder
    private func weatherMark(_ snapshot: LockScreenSnapshot) -> some View {
        if case .current = LockScreenWeather(snapshot.weather, now: entry.date) {
            AppleWeatherMark()
                .foregroundStyle(.paeoniaWidgetTextSecondary)
                .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func battery(_ snapshot: LockScreenSnapshot) -> some View {
        switch LockScreenBattery(snapshot.battery, now: entry.date) {
        case let .level(percent, isCharging):
            let level = LockScreenBattery.percentText(percent, locale: .current)
            value(level, symbol: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging))
                .accessibilityLabel(Text(isCharging
                    ? .widgetLockScreenTheirBatteryCharging(snapshot.partnerFirstName, level)
                    : .widgetLockScreenTheirBatteryLevel(snapshot.partnerFirstName, level)))
        case .tooOld:
            missing(symbol: "battery.0percent", reason: .widgetLockScreenTheirBatteryTooOld)
        case .notShared:
            missing(symbol: "battery.0percent", reason: .widgetLockScreenTheirBatteryNotShared)
        }
    }

    @ViewBuilder
    private func distance(_ snapshot: LockScreenSnapshot) -> some View {
        switch LockScreenDistance(snapshot.distance) {
        case .together:
            value(String(localized: .widgetLockScreenDistanceTogether), symbol: "heart.fill")
        case let .apart(meters):
            value(LockScreenDistance.text(meters: meters, locale: .current).combined, symbol: "mappin.and.ellipse")
        case .unavailable:
            missing(symbol: "mappin.and.ellipse", reason: .widgetLockScreenDistanceTurnOn)
        }
    }

    private func value(_ text: String, symbol: String) -> some View {
        Label {
            Text(verbatim: text)
                .monospacedDigit()
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.paeoniaWidgetAccentPrimary)
                .widgetAccentable()
        }
        .foregroundStyle(.paeoniaWidgetTextPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func missing(symbol: String, reason: LocalizedStringResource) -> some View {
        Label {
            Text(verbatim: "–")
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.paeoniaWidgetTextSecondary)
        }
        .foregroundStyle(.paeoniaWidgetTextSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(reason))
    }
}
#endif
