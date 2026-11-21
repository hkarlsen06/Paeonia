#if WIDGET_EXTENSION && DEBUG
import AppIntents
import SwiftUI
import WidgetKit

// Debug builds only. A phone test of whether a widget `Button(intent:)` with a foreground intent
// opens Paeonia and starts the call, before the call widgets are built on it
// (docs/calling-suite-plan.md, "Widgets"). The copy is not localized because no release build has it.

struct CallButtonTestWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PaeoniaCallButtonTestWidget", provider: Provider()) { _ in
            Button(intent: StartPartnerCallIntent(video: false)) {
                Label {
                    Text(verbatim: "Call test")
                } icon: {
                    Image(systemName: "phone.fill")
                }
                .font(.headline)
            }
            .containerBackground(.paeoniaWidgetBackground, for: .widget)
        }
        .configurationDisplayName(Text(verbatim: "Call button test"))
        .description(Text(verbatim: "Debug only. Tests a call button in a widget."))
        .supportedFamilies([.systemSmall])
    }

    private struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry { Entry(date: .now) }

        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
            completion(Entry(date: .now))
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [Entry(date: .now)], policy: .never))
        }
    }

    private struct Entry: TimelineEntry {
        let date: Date
    }
}
#endif
