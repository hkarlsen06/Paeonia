import SwiftUI

/// The partner's weather and battery in a small capsule on the bottom edge of their avatar on the
/// Us tab. A tap opens what the partner has right now (`PartnerStatusSheet`). Nothing shows while
/// there is neither, or outside a couple's tabs, which own the status model.
struct PartnerStatusBadge: View {
    let partnerName: String
    /// The bubbles' height while they show, and 0 once they are gone, so the story pill under the
    /// portrait can make room for them.
    var onBubbleHeight: (CGFloat) -> Void = { _ in }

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
            GlassEffectContainer(spacing: PaeoniaSpacing.space4) {
                HStack(spacing: PaeoniaSpacing.space4) {
                    if case let .current(temperature, symbol, _) = summary.weather {
                        bubble {
                            Image(systemName: symbol)
                                .symbolRenderingMode(.multicolor)
                                .accessibilityHidden(true)
                            Text(verbatim: LockScreenWeather.temperatureText(celsius: temperature, locale: .current))
                        }
                    }
                    if case let .level(percent, isCharging) = summary.battery {
                        bubble {
                            Image(systemName: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging))
                                .accessibilityHidden(true)
                            Text(verbatim: LockScreenBattery.percentText(percent, locale: .current))
                        }
                    }
                }
            }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onBubbleHeight($0) }
            .onDisappear { onBubbleHeight(0) }
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.homePartnerStatusTitle(partnerName)))
        .accessibilityValue(Text(PartnerStatusText.spoken(summary)))
        .accessibilityHint(Text(.homePartnerStatusHint))
        .accessibilityIdentifier("home.partnerStatus")
    }

    /// One value in its own drop of glass, so the map shows through.
    private func bubble(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: PaeoniaSpacing.space2) {
            content()
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.horizontal, PaeoniaSpacing.space8)
        .padding(.vertical, PaeoniaSpacing.space4)
        .glassEffect(.regular, in: .capsule)
    }
}
