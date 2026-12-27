import SwiftUI
import WeatherKit

/// SwiftUI advances each label when its displayed units change, independently of the panel's clock.
nonisolated enum PresenceAgeStyle: DiscreteFormatStyle {
    case away
    case reading
    /// In the largest unit only, where two have no room.
    case shortReading

    private static let units = Duration.UnitsFormatStyle(
        allowedUnits: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
    private static let largestUnit = Duration.UnitsFormatStyle(
        allowedUnits: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1,
        fractionalPart: .hide(rounded: .down))

    private var units: Duration.UnitsFormatStyle { self == .shortReading ? Self.largestUnit : Self.units }

    func format(_ value: Duration) -> String {
        let duration = units.format(max(.zero, value))
        switch self {
        case .away: return String(localized: .presenceStatusAwaySince(duration))
        case .reading, .shortReading: return String(localized: .presenceStatusReadingAge(duration))
        }
    }

    func discreteInput(before input: Duration) -> Duration? { units.discreteInput(before: input) }
    func discreteInput(after input: Duration) -> Duration? { units.discreteInput(after: input) }
}

/// The card only shows readings that are still current. The info sheet explains missing ones.
struct PresenceStatusReadings: View {
    let status: PartnerStatusModel
    let summary: PartnerStatusSummary
    let now: Date

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 26

    var body: some View {
        if summary.isBusy {
            row(symbol: "minus.circle.fill", tint: .paeoniaWarning) {
                Text(verbatim: PartnerStatusText.busy(until: summary.busyUntil))
            }
        }
        if let clock = summary.clock {
            row(symbol: "clock", value: clock.timeText(at: now)) {
                Text(.homePartnerStatusLocalTime)
            }
            .accessibilityIdentifier("presence.status.clock")
        }
        if case let .level(percent, charging) = summary.battery, let battery = status.reading?.battery {
            row(
                symbol: LockScreenBattery.symbolName(percent: percent, isCharging: charging),
                value: LockScreenBattery.percentText(percent, locale: .current)
            ) {
                Text(charging ? .presenceStatusCharging : .presenceStatusBattery)
            } detail: {
                age(battery.reportedAt)
            }
            .accessibilityIdentifier("presence.status.battery")
        }
        if case let .current(temperature, symbol, condition) = summary.weather, let weather = status.reading?.weather {
            Group {
                if let credit = status.weatherCredit {
                    Link(destination: credit.source.legalPageURL) {
                        let degrees = LockScreenWeather.temperatureText(celsius: temperature, locale: .current)
                        row(symbol: symbol, value: degrees) {
                            Text(verbatim: PartnerWeatherCondition.name(condition)
                                ?? String(localized: .presenceStatusWeather))
                        } detail: {
                            weatherDetail(reportedAt: weather.reportedAt, credit: credit)
                        }
                        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(.homePartnerStatusWeatherSources))
                    .accessibilityIdentifier("presence.status.weather")
                }
            }
            .task { await status.loadWeatherAttribution() }
        }
    }

    /// The icon stands before the label on the first line, with the detail under both. The value is
    /// centered against the two lines.
    private func row(
        symbol: String, value: String? = nil, tint: Color = .paeoniaTextSecondary,
        @ViewBuilder label: () -> some View, @ViewBuilder detail: () -> some View = { EmptyView() }
    ) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space2))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                    Image(systemName: symbol)
                        .font(.body)
                        .foregroundStyle(tint)
                        .frame(width: iconWidth, alignment: .leading)
                        .accessibilityHidden(true)
                    label()
                }
                detail()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let value {
                Text(verbatim: value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .layoutPriority(1)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func age(_ date: Date, style: PresenceAgeStyle = .reading) -> some View {
        Text(.durationOffset(to: date), format: style)
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.paeoniaTextSecondary)
    }

    /// The reading's age with Apple's credit after it. The age gives up its smaller unit first.
    private func weatherDetail(
        reportedAt: Date, credit: (source: WeatherAttribution, mark: UIImage)
    ) -> some View {
        let source = HStack(spacing: PaeoniaSpacing.space2) {
            Image(uiImage: credit.mark)
                .resizable()
                .scaledToFit()
                .frame(height: PaeoniaSpacing.space12)
                .accessibilityLabel(Text(verbatim: credit.source.serviceName))
            Image(systemName: "arrow.up.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) {
                age(reportedAt)
                source
            }
            HStack(spacing: PaeoniaSpacing.space8) {
                age(reportedAt, style: .shortReading)
                source
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                age(reportedAt)
                source
            }
        }
    }
}
