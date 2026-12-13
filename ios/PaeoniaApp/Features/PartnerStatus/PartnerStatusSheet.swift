import SwiftUI
import WeatherKit

/// What the partner has right now: their local time, their battery, how old their place on the map
/// is and the weather where they are, with how old each is. Apple asks for its Weather mark and a
/// link to its data sources wherever WeatherKit's weather shows, so the weather row carries both.
struct PartnerStatusSheet: View {
    let status: PartnerStatusModel
    let partnerName: String
    /// When the partner's place on the map was recorded. Nil without a map.
    let locationCapturedAt: Date?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { context in
                form(PartnerStatusSummary(status.reading, now: context.date), now: context.date)
            }
            .paeoniaGroupedList()
            .navigationTitle(Text(.homePartnerStatusTitle(partnerName)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { dismiss() }
                        .accessibilityIdentifier("partnerStatus.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { await status.askForFreshStatus() }
    }

    private func form(_ summary: PartnerStatusSummary, now: Date) -> some View {
        Form {
            Group {
                busySection(summary)
                if let clock = summary.clock {
                    Section {
                        LabeledContent {
                            Text(verbatim: clock.timeText(at: now))
                                .monospacedDigit()
                                .foregroundStyle(.paeoniaTextPrimary)
                        } label: {
                            Label { Text(.homePartnerStatusLocalTime) } icon: { Image(systemName: "clock") }
                        }
                    }
                }
                PartnerStatusReadings(
                    status: status, partnerName: partnerName, summary: summary, now: now,
                    locationCapturedAt: locationCapturedAt)
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .listSectionSpacing(PaeoniaSpacing.space12)
    }

    /// "Busy until 15:00" while the partner shows as busy.
    @ViewBuilder
    private func busySection(_ summary: PartnerStatusSummary) -> some View {
        if summary.isBusy {
            Section {
                Label {
                    Text(verbatim: PartnerStatusText.busy(until: summary.busyUntil))
                } icon: {
                    Image(systemName: "circle.fill").foregroundStyle(.paeoniaWarning)
                }
            }
        }
    }
}

/// The floating avatar shows only current readings. The sheet also explains missing readings
/// and says when the partner's location was recorded.
struct PartnerStatusReadings: View {
    let status: PartnerStatusModel
    let partnerName: String
    let summary: PartnerStatusSummary
    let now: Date
    var locationCapturedAt: Date?
    var currentOnly = false
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28

    var body: some View {
        Group {
            if currentOnly {
                if case .level = summary.battery {
                    batteryRow(summary.battery, now: now)
                        .accessibilityIdentifier("presence.status.battery")
                }
                if case .current = summary.weather {
                    weatherRow(summary.weather, now: now)
                }
            } else {
                Section {
                    batteryRow(summary.battery, now: now)
                }
                if let locationCapturedAt {
                    Section {
                        row(
                            title: Text(.homePartnerStatusLocation), detail: age(locationCapturedAt, now: now),
                            symbol: "location", isMulticolor: false
                        )
                        .accessibilityIdentifier("partnerStatus.location")
                    }
                }
                Section {
                    weatherRow(summary.weather, now: now)
                }
            }
        }
    }

    @ViewBuilder
    private func weatherRow(_ weather: LockScreenWeather, now: Date) -> some View {
        switch weather {
        case let .current(temperature, symbol, condition):
            VStack(alignment: .leading, spacing: 0) {
                if let credit = status.weatherCredit {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            currentWeather(temperature: temperature, symbol: symbol, condition: condition, now: now)
                            Spacer(minLength: PaeoniaSpacing.space8)
                            attribution(credit, alignment: .trailing)
                        }
                        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                            currentWeather(temperature: temperature, symbol: symbol, condition: condition, now: now)
                            attribution(credit, alignment: .leading)
                        }
                    }
                }
            }
            .task { await status.loadWeatherAttribution() }
        case .tooOld:
            row(title: Text(.homePartnerStatusWeatherTooOld), detail: nil, symbol: "cloud")
        case .notShared:
            row(title: Text(.homePartnerStatusWeatherNotShared), detail: nil, symbol: "cloud")
        }
    }

    @ViewBuilder
    private func batteryRow(_ battery: LockScreenBattery, now: Date) -> some View {
        switch battery {
        case let .level(percent, isCharging):
            row(
                title: Text(verbatim: PartnerStatusText.battery(percent: percent, isCharging: isCharging)),
                detail: status.reading?.battery.map { age($0.reportedAt, now: now) },
                symbol: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging)
            )
        case .tooOld:
            row(title: Text(.homePartnerStatusBatteryTooOld), detail: nil, symbol: "battery.0percent")
        case .notShared:
            row(title: Text(.homePartnerStatusBatteryNotShared(partnerName)), detail: nil, symbol: "battery.0percent")
        }
    }

    /// A multicolor symbol keeps its own colors, such as a battery's. Another takes the accent, as
    /// the clock does.
    private func row(title: Text, detail: Text?, symbol: String, isMulticolor: Bool = true) -> some View {
        HStack(spacing: currentOnly ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) {
            Image(systemName: symbol)
                .symbolRenderingMode(isMulticolor ? .multicolor : .monochrome)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                title
                    .font(PaeoniaTypography.body)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.paeoniaTextPrimary)
                if let detail {
                    detail
                        .font(PaeoniaTypography.caption)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func currentWeather(temperature: Double, symbol: String, condition: String, now: Date) -> some View {
        row(
            title: Text(verbatim: PartnerStatusText.weather(temperatureC: temperature, condition: condition)),
            detail: status.reading?.weather.map { age($0.reportedAt, now: now) },
            symbol: symbol
        )
    }

    /// "24 minutes ago", or "Just now" under a minute, which also covers a phone whose clock runs a
    /// little ahead. The sheet's timeline redraws it every minute.
    private func age(_ date: Date, now: Date) -> Text {
        guard now.timeIntervalSince(date) >= 60 else { return Text(.homePartnerStatusJustNow) }
        let style = Date.RelativeFormatStyle(
            presentation: .named, unitsStyle: .wide, capitalizationContext: .beginningOfSentence
        )
        return Text(verbatim: date.formatted(style))
    }

    /// Apple's Weather mark over the link to the data sources behind the weather, as one link.
    private func attribution(
        _ credit: (source: WeatherAttribution, mark: UIImage), alignment: HorizontalAlignment
    ) -> some View {
        Link(destination: credit.source.legalPageURL) {
            VStack(alignment: alignment, spacing: PaeoniaSpacing.space4) {
                Image(uiImage: credit.mark)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 12)
                    .accessibilityLabel(Text(verbatim: credit.source.serviceName))
                Text(.homePartnerStatusWeatherSources)
                    .font(PaeoniaTypography.caption)
            }
            .paeoniaTapTarget()
        }
        .buttonStyle(.borderless)
    }
}
