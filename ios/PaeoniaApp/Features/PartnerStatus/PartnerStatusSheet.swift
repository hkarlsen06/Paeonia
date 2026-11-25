import SwiftUI
import WeatherKit

/// What the partner has right now: their local time, their battery and the weather where they are,
/// with how old each is. Apple asks for its Weather mark and a link to its data sources wherever
/// WeatherKit's weather shows, so the sheet carries both.
struct PartnerStatusSheet: View {
    let status: PartnerStatusModel
    let partnerName: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var attribution: WeatherAttribution?

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { context in
                form(PartnerStatusSummary(status.reading, now: context.date), now: context.date)
            }
            .paeoniaGroupedList()
            .navigationTitle(Text(.homePartnerStatusTitle(partnerName)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(.commonDone) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { attribution = try? await WeatherService.shared.attribution }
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
                                .foregroundStyle(.paeoniaTextPrimary)
                        } label: {
                            Label { Text(.homePartnerStatusLocalTime) } icon: { Image(systemName: "clock") }
                        }
                    }
                }
                Section {
                    batteryRow(summary.battery, now: now)
                }
                // Last, so Apple's mark and link close the sheet instead of sitting between rows.
                Section {
                    weatherRow(summary.weather, now: now)
                } footer: {
                    attributionFooter
                }
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .listSectionSpacing(PaeoniaSpacing.space12)
    }

    @ViewBuilder
    private func weatherRow(_ weather: LockScreenWeather, now: Date) -> some View {
        switch weather {
        case let .current(temperature, symbol, condition):
            row(
                title: Text(verbatim: PartnerStatusText.weather(temperatureC: temperature, condition: condition)),
                detail: updated(status.reading?.weather?.reportedAt, now: now),
                symbol: symbol
            )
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
                detail: updated(status.reading?.battery?.reportedAt, now: now),
                symbol: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging)
            )
        case .tooOld:
            row(title: Text(.homePartnerStatusBatteryTooOld), detail: nil, symbol: "battery.0percent")
        case .notShared:
            row(title: Text(.homePartnerStatusBatteryNotShared(partnerName)), detail: nil, symbol: "battery.0percent")
        }
    }

    private func row(title: Text, detail: Text?, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                title
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                if let detail {
                    detail
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        } icon: {
            Image(systemName: symbol)
                .symbolRenderingMode(.multicolor)
        }
        .accessibilityElement(children: .combine)
    }

    /// "Updated 10 minutes ago".
    private func updated(_ date: Date?, now: Date) -> Text? {
        date.map { Text(.homePartnerStatusUpdated($0.formatted(.relative(presentation: .named, unitsStyle: .wide)))) }
    }

    /// Apple's Weather mark, and the link to the data sources behind the weather.
    @ViewBuilder
    private var attributionFooter: some View {
        if let attribution {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                AsyncImage(
                    url: colorScheme == .dark ? attribution.combinedMarkDarkURL : attribution.combinedMarkLightURL
                ) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                .frame(height: 12)
                .accessibilityLabel(Text(verbatim: attribution.serviceName))
                Link(destination: attribution.legalPageURL) {
                    Text(.homePartnerStatusWeatherSources)
                }
                .font(PaeoniaTypography.caption)
            }
            .padding(.top, PaeoniaSpacing.space4)
        }
    }

    /// "Busy until 15:00" while the partner shows as busy.
    @ViewBuilder
    private func busySection(_ summary: PartnerStatusSummary) -> some View {
        if summary.isBusy {
            Section {
                Label {
                    Text(verbatim: PartnerStatusText.busy(until: summary.busyUntil))
                } icon: {
                    Image(systemName: "circle.fill").foregroundStyle(.paeoniaError)
                }
            }
        }
    }
}
