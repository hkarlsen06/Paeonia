import SwiftUI

/// The partner's weather and battery in a small capsule on the bottom edge of their avatar on the
/// Us tab. A tap opens what the partner has right now (`PartnerStatusSheet`). Nothing shows while
/// there is neither, or outside a couple's tabs, which own the status model.
struct PartnerStatusBadge: View {
    let partnerName: String

    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?
    @State private var isShowingSheet = false

    var body: some View {
        if let status {
            TimelineView(.everyMinute) { context in
                let summary = PartnerStatusSummary(status.reading, now: context.date)
                if summary.hasBadge {
                    button(summary, now: context.date)
                }
            }
            .sheet(isPresented: $isShowingSheet) {
                PartnerStatusSheet(status: status, partnerName: partnerName)
            }
            .preference(key: HomeIsCoveredKey.self, value: isShowingSheet)
        }
    }

    private func button(_ summary: PartnerStatusSummary, now: Date) -> some View {
        Button {
            isShowingSheet = true
        } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                if case let .current(temperature, symbol, _) = summary.weather {
                    HStack(spacing: PaeoniaSpacing.space2) {
                        Image(systemName: symbol)
                            .symbolRenderingMode(.multicolor)
                        Text(verbatim: LockScreenWeather.temperatureText(celsius: temperature, locale: .current))
                    }
                }
                if case let .level(percent, isCharging) = summary.battery {
                    HStack(spacing: PaeoniaSpacing.space2) {
                        Image(systemName: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging))
                        Text(verbatim: LockScreenBattery.percentText(percent, locale: .current))
                    }
                }
            }
            .modifier(StoryBadgeStyle())
            .fixedSize()
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.homePartnerStatusTitle(partnerName)))
        .accessibilityValue(Text(PartnerStatusText.spoken(summary)))
        .accessibilityHint(Text(.homePartnerStatusHint))
        .accessibilityIdentifier("home.partnerStatus")
    }
}
