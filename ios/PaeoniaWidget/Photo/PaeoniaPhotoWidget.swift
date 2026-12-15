#if WIDGET_EXTENSION
import SwiftUI
import UIKit
import WidgetKit

/// The photo the partner put on this person's Home Screen. Home Screen only: a photo is too
/// private for the Lock Screen. A push from the server reloads it when the partner sends a new one.
struct PaeoniaPhotoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetPhotoFiles.kind, provider: PhotoWidgetTimelineProvider()) { entry in
            PhotoWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(String(localized: .widgetPhotoTitle))
        .description(String(localized: .widgetPhotoDescription))
        .pushHandler(PaeoniaWidgetPushHandler.self)
        // The photo fills the widget to its edges.
        .contentMarginsDisabled()
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct PhotoWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let content: PhotoWidgetContent
}

enum PhotoWidgetContent: Sendable {
    /// The partner has put no photo here, or the person has no couple.
    case empty
    case photo(image: UIImage, senderName: String?)
}

/// Reads `Widget/photo.json` and the copy for `family`. Anything missing or unreadable shows the
/// empty state, never an older photo.
enum PhotoWidgetStore {
    static func loadContent(for family: WidgetFamily) -> PhotoWidgetContent {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.no.paeonia.app"
        ),
            WidgetProjectionApproval.permitsPreview(
                in: containerURL, defaults: UserDefaults(suiteName: "group.no.paeonia.app"), drawing: false
            ),
            let payload = WidgetPhotoPayload.load(in: containerURL),
            let path = payload.path(for: family == .systemSmall ? "small" : "large"),
            let bytes = try? WidgetProjection.read(containerURL.appendingPathComponent(path), in: containerURL),
            let image = UIImage(data: bytes)
        else {
            return .empty
        }
        return .photo(image: image, senderName: nil)
    }
}

struct PhotoWidgetTimelineProvider: TimelineProvider {
    /// How long a reload waits for the refresh before it shows what is already on disk.
    private static let refreshDeadline: Duration = .seconds(15)

    func placeholder(in context: Context) -> PhotoWidgetEntry {
        PhotoWidgetEntry(date: .now, content: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (PhotoWidgetEntry) -> Void) {
        completion(PhotoWidgetEntry(
            date: .now,
            content: context.isPreview ? .empty : PhotoWidgetStore.loadContent(for: context.family)
        ))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<PhotoWidgetEntry>) -> Void) {
        let family = context.family
        Task {
            await Self.refreshWithinDeadline()
            let content = PhotoWidgetStore.loadContent(for: family)
            let now = Date.now
            let calendar = Calendar.current
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                ?? now.addingTimeInterval(24 * 60 * 60)
            completion(Timeline(
                entries: [
                    PhotoWidgetEntry(date: now, content: content),
                    PhotoWidgetEntry(date: tomorrow, content: content),
                ],
                // No polling. A new photo sends a widget push, and every reload spends the
                // same daily budget those pushes need.
                policy: .atEnd
            ))
        }
    }

    private static func refreshWithinDeadline() async {
        let deadline = refreshDeadline
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await PaeoniaWidgetRefreshService.refresh() }
            group.addTask { try? await Task.sleep(for: deadline) }
            // The first child to finish wins, and cancelling stops the other.
            _ = await group.next()
            group.cancelAll()
        }
    }
}

struct PhotoWidgetEntryView: View {
    let entry: PhotoWidgetEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .containerBackground(for: .widget) { background }
            .widgetURL(URL(string: "paeonia://widget/photo"))
    }

    @ViewBuilder
    private var content: some View {
        switch entry.content {
        case .empty:
            emptyState
        case let .photo(_, senderName):
            // StandBy can show the widget while the phone is locked.
            if redactionReasons.contains(.privacy) {
                hiddenState
            } else {
                // The image still has a VoiceOver element when the sender has no name.
                Color.clear
                    .overlay(alignment: .bottomLeading) { nameLabel(senderName) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(photoAccessibilityLabel(senderName))
                    .accessibilityAddTraits(.isImage)
                    .privacySensitive()
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        if case let .photo(image, _) = entry.content, !redactionReasons.contains(.privacy) {
            Image(uiImage: image)
                .resizable()
                // Clear and tinted Home Screens would paint the photo in one color.
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFill()
                .privacySensitive()
                // The name label above carries the photo's VoiceOver label.
                .accessibilityHidden(true)
        } else {
            Color.paeoniaWidgetBackground
        }
    }

    @ViewBuilder
    private func nameLabel(_ senderName: String?) -> some View {
        if let senderName, !senderName.isEmpty {
            Text(verbatim: senderName)
                .font(PaeoniaWidgetTypography.metadata(family: family))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.paeoniaWidgetBackground.paeoniaShade(.dense), in: Capsule())
                .padding(12)
                .privacySensitive()
        }
    }

    private func photoAccessibilityLabel(_ senderName: String?) -> Text {
        if let senderName, !senderName.isEmpty {
            return Text(.widgetPhotoAccessibility(senderName))
        }
        return Text(.widgetPhotoAccessibilityUnnamed)
    }

    private var emptyState: some View {
        VStack(spacing: PaeoniaWidgetSpacing.space8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: family == .systemSmall ? 24 : 30, weight: .semibold))
                .foregroundStyle(.paeoniaWidgetAccentPrimary)
                .accessibilityHidden(true)
            Text(.widgetPhotoEmptyTitle)
                .font(PaeoniaWidgetTypography.title(family: family))
                .foregroundStyle(.paeoniaWidgetTextPrimary)
            Text(.widgetPhotoEmptyMessage)
                .font(PaeoniaWidgetTypography.metadata(family: family))
                .foregroundStyle(.paeoniaWidgetTextSecondary)
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.85)
        .padding(16)
    }

    private var hiddenState: some View {
        VStack(spacing: PaeoniaWidgetSpacing.space8) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: family == .systemSmall ? 22 : 28, weight: .semibold))
                .foregroundStyle(.paeoniaWidgetAccentPrimary)
                .accessibilityHidden(true)
            Text(.widgetRedactedTitle)
                .font(PaeoniaWidgetTypography.title(family: family))
                .foregroundStyle(.paeoniaWidgetTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}
#endif
