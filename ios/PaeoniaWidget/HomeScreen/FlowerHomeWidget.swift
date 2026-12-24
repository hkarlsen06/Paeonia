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
            // Three days before the trip the flower is almost open.
            provider: CountdownTimelineProvider(daysToSampleTrip: 3)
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
            } else if snapshot.knowsDates {
                unavailable(.widgetHomeCountdownAddDate)
                    .widgetURL(LockScreenURL.dates)
            } else {
                unavailable(.widgetHomeCountdownOpenToSee, shortMessage: .widgetPlaceholderAction)
                    .widgetURL(LockScreenURL.dates)
            }
        } else {
            unavailable(.widgetPlaceholderAction)
        }
    }

    private func unavailable(
        _ message: LocalizedStringResource, shortMessage: LocalizedStringResource? = nil
    ) -> some View {
        HomeWidgetUnavailableView(
            symbol: "camera.macro", title: .widgetHomeFlowerName, message: message, shortMessage: shortMessage
        )
        .padding(margins)
    }

    @ViewBuilder
    private func content(_ flower: LockScreenFlower) -> some View {
        if family == .systemSmall {
            // The flower has the corner the words don't need, and ends above the word beside the number.
            words(flower)
                .padding(margins)
                .background(alignment: .topTrailing) {
                    picture(flower)
                        .containerRelativeFrame([.horizontal, .vertical]) { length, _ in length - 48 }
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
                hero(String(localized: .widgetHomeFlowerTogether))
            } else {
                switch LockScreenCountdown.Remaining(days: flower.daysLeft) {
                case .today, .tomorrow:
                    hero(LockScreenCountdown.Remaining(days: flower.daysLeft).text)
                case let .days(days):
                    if family == .systemSmall {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            HomeWidgetHeroText(text: days.formatted())
                            Text(.widgetHomeFlowerUnit)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.paeoniaWidgetTextPrimary)
                        }
                    } else {
                        HomeWidgetHeroText(text: days.formatted())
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

    /// A word in place of the number. On the small widget it is smaller, or it would lie on the petals.
    @ViewBuilder
    private func hero(_ word: String) -> some View {
        if family == .systemSmall {
            Text(word)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.paeoniaWidgetTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        } else {
            HomeWidgetHeroText(text: word)
        }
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
    CountdownEntry(date: .now, snapshot: .sample(now: .now, daysToTrip: 3), choiceID: nil)
    CountdownEntry(date: .now, snapshot: nil, choiceID: nil)
}

#Preview("Flower medium", as: .systemMedium) {
    FlowerHomeWidget()
} timeline: {
    CountdownEntry(date: .now, snapshot: .sample(now: .now, daysToTrip: 3), choiceID: nil)
}
#endif
