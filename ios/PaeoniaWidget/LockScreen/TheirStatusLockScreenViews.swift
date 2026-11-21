#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

/// "Their battery": a gauge of the partner's battery with a bolt while it charges, or one line.
struct TheirBatteryLockScreenView: View {
    @Environment(\.widgetFamily) private var family

    let entry: LockScreenEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            let battery = LockScreenBattery(snapshot.battery, now: entry.date)
            if family == .accessoryInline {
                inline(battery, partnerName: snapshot.partnerFirstName)
            } else {
                circular(battery)
            }
        } else {
            LockScreenUnavailableView(symbol: "battery.75percent", title: .widgetLockScreenTheirBatteryName)
        }
    }

    @ViewBuilder
    private func inline(_ battery: LockScreenBattery, partnerName: String) -> some View {
        switch battery {
        case let .level(percent, isCharging):
            let level = LockScreenBattery.percentText(percent, locale: .current)
            Label {
                Text(isCharging
                    ? .widgetLockScreenTheirBatteryCharging(partnerName, level)
                    : .widgetLockScreenTheirBatteryLevel(partnerName, level))
            } icon: {
                Image(systemName: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging))
            }
        case .tooOld:
            Label { Text(.widgetLockScreenTheirBatteryTooOld) } icon: { Image(systemName: "battery.0percent") }
        case .notShared:
            Label { Text(.widgetLockScreenTheirBatteryNotShared) } icon: { Image(systemName: "battery.0percent") }
        }
    }

    @ViewBuilder
    private func circular(_ battery: LockScreenBattery) -> some View {
        switch battery {
        case let .level(percent, isCharging):
            Gauge(value: Double(percent), in: 0...100) {
                Image(systemName: isCharging ? "bolt.fill" : "battery.100percent")
            } currentValueLabel: {
                VStack(spacing: 0) {
                    if isCharging {
                        Image(systemName: "bolt.fill").font(.system(size: 9)).accessibilityHidden(true)
                    }
                    Text(percent.formatted())
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.6)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.widgetLockScreenTheirBatteryName))
            .accessibilityValue(Text(verbatim: LockScreenBattery.percentText(percent, locale: .current)))
        case .tooOld:
            TheirStatusPlaceholderCircle(symbol: "battery.0percent", label: .widgetLockScreenTheirBatteryTooOld)
        case .notShared:
            TheirStatusPlaceholderCircle(symbol: "battery.0percent", label: .widgetLockScreenTheirBatteryNotShared)
        }
    }
}

/// "Their weather": the symbol and temperature where the partner is, or one line.
struct TheirWeatherLockScreenView: View {
    @Environment(\.widgetFamily) private var family

    let entry: LockScreenEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            let weather = LockScreenWeather(snapshot.weather, now: entry.date)
            if family == .accessoryInline {
                inline(weather, partnerName: snapshot.partnerFirstName)
            } else {
                circular(weather)
            }
        } else {
            LockScreenUnavailableView(symbol: "cloud.sun", title: .widgetLockScreenTheirWeatherName)
        }
    }

    @ViewBuilder
    private func inline(_ weather: LockScreenWeather, partnerName: String) -> some View {
        switch weather {
        case let .current(temperature, symbol, _):
            Label {
                Text(.widgetLockScreenTheirWeatherInline(
                    LockScreenWeather.temperatureText(celsius: temperature, locale: .current), partnerName
                ))
            } icon: {
                Image(systemName: symbol)
            }
        case .tooOld:
            Label { Text(.widgetLockScreenTheirWeatherTooOld) } icon: { Image(systemName: "cloud") }
        case .notShared:
            Label { Text(.widgetLockScreenTheirWeatherNotShared) } icon: { Image(systemName: "cloud") }
        }
    }

    @ViewBuilder
    private func circular(_ weather: LockScreenWeather) -> some View {
        switch weather {
        case let .current(temperature, symbol, _):
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: symbol)
                        .font(.system(size: 15))
                        .accessibilityHidden(true)
                    Text(verbatim: LockScreenWeather.temperatureText(celsius: temperature, locale: .current))
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                .padding(.horizontal, 4)
                .widgetAccentable()
            }
            .accessibilityElement(children: .combine)
        case .tooOld:
            TheirStatusPlaceholderCircle(symbol: "cloud", label: .widgetLockScreenTheirWeatherTooOld)
        case .notShared:
            TheirStatusPlaceholderCircle(symbol: "cloud", label: .widgetLockScreenTheirWeatherNotShared)
        }
    }
}

/// The round widget while there is nothing to show: the symbol over a dash, with the reason for
/// VoiceOver. It shows no old number.
struct TheirStatusPlaceholderCircle: View {
    let symbol: String
    let label: LocalizedStringResource

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: symbol).font(.system(size: 13))
                Text(verbatim: "–").font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
    }
}
#endif
