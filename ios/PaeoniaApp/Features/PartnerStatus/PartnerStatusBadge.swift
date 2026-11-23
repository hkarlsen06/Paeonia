import SwiftUI

/// The partner's weather and battery as glass bubbles under their portrait on the Us tab. While
/// they show as busy, "Busy" comes first in the battery's place. A tap opens what the partner has right now
/// (`PartnerStatusSheet`). Nothing shows while there is none of these, or outside a couple's tabs,
/// which own the status model.
struct PartnerStatusBadge: View {
    let partnerName: String
    /// The bubbles' height, 0 while there are none, so the story pill under the portrait can make
    /// room for them.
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
            // The timeline lives as long as the badge, so it reports 0 when the bubbles go.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onBubbleHeight($0) }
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
                    if summary.isBusy {
                        BusyBubble()
                    }
                    if case let .current(temperature, symbol, _) = summary.weather {
                        StatusBubble {
                            Image(systemName: symbol)
                                .symbolRenderingMode(.multicolor)
                                .accessibilityHidden(true)
                            Text(verbatim: LockScreenWeather.temperatureText(celsius: temperature, locale: .current))
                        }
                    }
                    // Two bubbles fit beside the story pill, so busy takes the battery's place.
                    // The sheet still shows the battery.
                    if !summary.isBusy, case let .level(percent, isCharging) = summary.battery {
                        StatusBubble {
                            Image(systemName: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging))
                                .accessibilityHidden(true)
                            Text(verbatim: LockScreenBattery.percentText(percent, locale: .current))
                        }
                    }
                }
            }
            .fixedSize()
            // The layout takes the bubbles' own height, so the story pill can sit right under them.
            // The tap area reaches past them to a comfortable size.
            .contentShape(.rect.inset(by: -PaeoniaSpacing.space12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.homePartnerStatusTitle(partnerName)))
        .accessibilityValue(Text(PartnerStatusText.spoken(summary)))
        .accessibilityHint(Text(.homePartnerStatusHint))
        .accessibilityIdentifier("home.partnerStatus")
    }
}

/// One value under a portrait on the Us tab in its own drop of glass, so the map shows through.
struct StatusBubble<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space2) {
            content
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.horizontal, PaeoniaSpacing.space8)
        .padding(.vertical, PaeoniaSpacing.space4)
        .glassEffect(.regular, in: .capsule)
    }
}

/// "Busy" with a red dot, the same under either partner's portrait.
struct BusyBubble: View {
    var body: some View {
        StatusBubble {
            Circle()
                .fill(Color.paeoniaError)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            // A dot alone reads as a recording light, so it says what it means.
            Text(.homePartnerStatusBusy)
        }
    }
}
