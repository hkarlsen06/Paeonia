#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

// Shared pieces of the Home Screen widgets that read the snapshot. They sit on
// the same plum background as the drawing widget (`PaeoniaWidgetTheme.swift`).

/// The small line at the top of a widget: a symbol and the widget's name.
struct HomeWidgetHeader: View {
    let symbol: String
    let title: Text

    var body: some View {
        Label { title } icon: { Image(systemName: symbol) }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.paeoniaWidgetAccentPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .widgetAccentable()
    }
}

/// A big number or word. It shrinks before it gets cut off.
struct HomeWidgetHeroText: View {
    @Environment(\.widgetFamily) private var family

    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: family == .systemSmall ? 44 : 52, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.paeoniaWidgetTextPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }
}

/// A thin bar from 0 to 1, such as how far along the next milestone is.
struct HomeWidgetProgressBar: View {
    let value: Double

    var body: some View {
        Capsule()
            .fill(Color.paeoniaWidgetTextPrimary.paeoniaShade(.subtle))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(Color.paeoniaWidgetAccentPrimary)
                        .frame(width: proxy.size.width * min(1, max(0, value)))
                }
            }
            .frame(height: 6)
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

/// A button-shaped line that tells the person what a tap does. The whole widget
/// is the tap target, so this is not a control of its own.
struct HomeWidgetActionPill: View {
    let title: LocalizedStringResource
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(renderingMode == .fullColor ? Color.paeoniaWidgetBackground : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                if renderingMode == .fullColor {
                    Capsule().fill(Color.paeoniaWidgetAccentPrimary)
                } else {
                    // Tinting a solid fill and its title together erases the title.
                    Capsule().strokeBorder(.primary, lineWidth: 1).widgetAccentable()
                }
            }
    }
}

/// The state with nothing to show: signed out, not paired, no date added yet, or
/// nothing from the app that still counts. It names the widget and says what to do. It never
/// shows numbers or text from the couple.
struct HomeWidgetUnavailableView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let symbol: String
    let title: LocalizedStringResource
    let message: LocalizedStringResource
    /// Takes over when the text is too large for all of `message`.
    var shortMessage: LocalizedStringResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HomeWidgetHeader(symbol: symbol, title: Text(title))
            Spacer(minLength: 0)
            // Beside the text and not behind it, so a long message wraps before it reaches the symbol.
            HStack(alignment: .bottom, spacing: 12) {
                Group {
                    if let shortMessage {
                        ViewThatFits(in: .vertical) {
                            Text(message)
                            Text(shortMessage).lineLimit(4).minimumScaleFactor(0.85)
                        }
                    } else {
                        Text(message).lineLimit(4).minimumScaleFactor(0.85)
                    }
                }
                .font(family == .systemSmall ? .callout.weight(.semibold) : .title3.weight(.semibold))
                .foregroundStyle(.paeoniaWidgetTextPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The message needs the whole width of a small widget, and of any widget at the largest text sizes.
                if family != .systemSmall, !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: symbol)
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(Color.paeoniaWidgetAccentPrimary.paeoniaShade(.soft))
                        .accessibilityHidden(true)
                }
            }
            // Before the spacer, so the long text gets all the height there is.
            .layoutPriority(shortMessage == nil ? 0 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}
#endif
