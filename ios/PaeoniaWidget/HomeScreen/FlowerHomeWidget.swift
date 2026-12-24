#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

/// The countdown widget's other look: the couple's flower, which opens a little each day until the
/// date. A widget can't run Metal, so it shows pictures of the app's own flower (`FlowerPicture`).
/// It has the countdown widget's settings and timeline.
struct FlowerHomeWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: HomeScreenWidgetKind.flower,
            intent: CountdownWidgetIntent.self,
            provider: CountdownTimelineProvider()
        ) { entry in
            FlowerHomeView(entry: entry)
                .privacySensitive()
                .containerBackground(for: .widget) { FlowerWidgetBackground() }
        }
        .configurationDisplayName(String(localized: .widgetHomeFlowerName))
        .description(String(localized: .widgetHomeFlowerDescription))
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
        .pushHandler(PaeoniaWidgetPushHandler.self)
    }
}

private struct FlowerHomeView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins

    let entry: CountdownEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            if let flower = LockScreenFlower(
                snapshot: snapshot, choiceID: entry.choiceID, now: entry.date, calendar: .current) {
                content(flower)
                    .accessibilityElement(children: .combine)
                    .widgetURL(LockScreenURL.dates)
            } else {
                unavailable(.widgetHomeCountdownAddDate)
                    .widgetURL(LockScreenURL.dates)
            }
        } else {
            unavailable(.widgetPlaceholderAction)
        }
    }

    private func unavailable(_ message: LocalizedStringResource) -> some View {
        HomeWidgetUnavailableView(symbol: "camera.macro", title: .widgetHomeFlowerName, message: message)
            .padding(margins)
    }

    @ViewBuilder
    private func content(_ flower: LockScreenFlower) -> some View {
        if family == .systemSmall {
            // The flower has the corner the words don't need.
            words(flower)
                .padding(margins)
                .background(alignment: .topTrailing) {
                    picture(flower)
                        .containerRelativeFrame([.horizontal, .vertical]) { length, _ in length * 0.80 }
                        .offset(x: 10, y: -6)
                }
        } else {
            HStack(spacing: 0) {
                picture(flower)
                    .padding(.vertical, 2)
                words(flower)
                    .padding(margins)
            }
        }
    }

    private func picture(_ flower: LockScreenFlower) -> some View {
        Image(FlowerPicture.name(daysLeft: flower.daysLeft))
            .resizable()
            // Tinted and clear Home Screens keep the petals' shading in their own color.
            .widgetAccentedRenderingMode(.accentedDesaturated)
            .scaledToFit()
            .accessibilityHidden(true)
    }

    private func words(_ flower: LockScreenFlower) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            if flower.subject == .together {
                HomeWidgetHeroText(text: String(localized: .widgetHomeFlowerTogether))
            } else {
                switch LockScreenCountdown.Remaining(days: flower.daysLeft) {
                case .today, .tomorrow:
                    HomeWidgetHeroText(text: LockScreenCountdown.Remaining(days: flower.daysLeft).text)
                case let .days(days):
                    HomeWidgetHeroText(text: days.formatted())
                    if family != .systemSmall {
                        Text(.widgetHomeCountdownUnit)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.paeoniaWidgetTextSecondary)
                    }
                }
                title(flower.subject)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.paeoniaWidgetTextPrimary)
                    .lineLimit(family == .systemSmall ? 1 : 2)
                    .minimumScaleFactor(0.85)
            }
            if family != .systemSmall { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The couple's own text is hidden on a locked phone, as in the countdown widget.
    @ViewBuilder
    private func title(_ subject: LockScreenFlower.Subject) -> some View {
        switch subject {
        case .together: EmptyView()
        case let .date(item) where item.isPrivateTitle: Text(item.title).privacySensitive()
        case let .date(item): Text(item.title)
        case let .anniversary(years): Text(.widgetHomeFlowerYears(years))
        case let .daysTogether(days): Text(.widgetHomeFlowerDays(days))
        }
    }
}

/// The widgets' plum with the flower's own light on it. The system removes it on tinted and clear
/// Home Screens.
private struct FlowerWidgetBackground: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Color.paeoniaWidgetBackground
            .overlay {
                RadialGradient(
                    colors: [Color.paeoniaWidgetAccentPrimary.paeoniaShade(.soft), .clear],
                    center: family == .systemSmall ? UnitPoint(x: 0.6, y: 0.38) : UnitPoint(x: 0.24, y: 0.45),
                    startRadius: 0, endRadius: family == .systemSmall ? 120 : 150)
            }
    }
}

#Preview("Flower small", as: .systemSmall) {
    FlowerHomeWidget()
} timeline: {
    CountdownEntry(date: .now, snapshot: .sample(now: .now), choiceID: nil)
    CountdownEntry(date: .now, snapshot: nil, choiceID: nil)
}

#Preview("Flower medium", as: .systemMedium) {
    FlowerHomeWidget()
} timeline: {
    CountdownEntry(date: .now, snapshot: .sample(now: .now), choiceID: nil)
}
#endif
