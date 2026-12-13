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
                circular(battery, partnerName: snapshot.partnerFirstName)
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
    private func circular(_ battery: LockScreenBattery, partnerName: String) -> some View {
        switch battery {
        case let .level(percent, isCharging):
            let level = LockScreenBattery.percentText(percent, locale: .current)
            Gauge(value: Double(percent), in: 0...100) {
                Image(systemName: isCharging ? "bolt.fill" : "battery.100percent")
            } currentValueLabel: {
                VStack(spacing: 0) {
                    if isCharging {
                        Image(systemName: "bolt.fill").font(.system(size: 9)).accessibilityHidden(true)
                    }
                    Text(percent.formatted())
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(isCharging
                ? .widgetLockScreenTheirBatteryCharging(partnerName, level)
                : .widgetLockScreenTheirBatteryLevel(partnerName, level)))
        case .tooOld:
            TheirStatusPlaceholderCircle(symbol: "battery.0percent", label: .widgetLockScreenTheirBatteryTooOld)
        case .notShared:
            TheirStatusPlaceholderCircle(symbol: "battery.0percent", label: .widgetLockScreenTheirBatteryNotShared)
        }
    }
}

/// "Their weather": the partner's name, the symbol and temperature where they are, and Apple's
/// Weather mark, which WeatherKit requires wherever its data shows. Only the rectangular family has
/// room for the mark, so the widget comes in no other size.
struct TheirWeatherLockScreenView: View {
    let entry: LockScreenEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: snapshot.partnerFirstName)
                    .font(.headline)
                    .minimumScaleFactor(0.8)
                    .widgetAccentable()
                weather(LockScreenWeather(snapshot.weather, now: entry.date))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LockScreenUnavailableView(symbol: "cloud.sun", title: .widgetLockScreenTheirWeatherName)
        }
    }

    @ViewBuilder
    private func weather(_ weather: LockScreenWeather) -> some View {
        switch weather {
        case let .current(temperature, symbol, _):
            Label {
                Text(verbatim: LockScreenWeather.temperatureText(celsius: temperature, locale: .current))
                    .monospacedDigit()
            } icon: {
                Image(systemName: symbol)
            }
            .font(.system(size: 20, weight: .bold, design: .rounded))
            .minimumScaleFactor(0.7)
            AppleWeatherMark()
                .foregroundStyle(.secondary)
        case .tooOld:
            Text(.widgetLockScreenTheirWeatherTooOld)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .notShared:
            Text(.widgetLockScreenTheirWeatherNotShared)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// Apple's Weather mark as WeatherKit's attribution asks for it: the image the app saved
/// (`WeatherMarkFiles`), or until then a drawn copy. The legal link to the data sources is in the app
/// the widget opens (`PartnerStatusSheet`).
struct AppleWeatherMark: View {
    @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 11

    var body: some View {
        Group {
            if let image = savedMark {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(height: size * 1.2)
            } else {
                Text(drawnMark)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Apple Weather"))
    }

    private var savedMark: UIImage? {
        WeatherMarkFiles.url.flatMap { UIImage(contentsOfFile: $0.path()) }
    }

    /// The logo is SF's Apple character (U+F8FF), so it stands on the word's baseline as in Apple's
    /// mark, where it is about a third taller than the capitals. The `apple.logo` symbol hangs below
    /// the baseline instead.
    private var drawnMark: AttributedString {
        var logo = AttributedString("\u{F8FF}")
        logo.font = .system(size: size * 1.35, weight: .medium)
        var word = AttributedString(" Weather")
        word.font = .system(size: size, weight: .medium)
        return logo + word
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
