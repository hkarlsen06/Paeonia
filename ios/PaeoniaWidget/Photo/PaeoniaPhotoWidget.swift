#if WIDGET_EXTENSION
import ImageIO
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
    case photo(UIImage)
}

/// Reads `Widget/photo.json` and the copy for `family`. Anything missing or unreadable shows the
/// empty state, never an older photo.
enum PhotoWidgetStore {
    /// `pixelSize` is the widget's size in pixels.
    static func loadContent(for family: WidgetFamily, pixelSize: CGSize) -> PhotoWidgetContent {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.no.paeonia.app"
        ),
            WidgetProjectionApproval.permitsPreview(
                in: containerURL, defaults: UserDefaults(suiteName: "group.no.paeonia.app"), drawing: false
            ),
            let payload = WidgetPhotoPayload.load(in: containerURL),
            let path = payload.path(for: family == .systemSmall ? "small" : "large"),
            let bytes = try? WidgetProjection.read(containerURL.appendingPathComponent(path), in: containerURL),
            let image = image(from: bytes, filling: pixelSize)
        else {
            return .empty
        }
        return .photo(image)
    }

    private static func image(from bytes: Data, filling pixelSize: CGSize) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let photo = CGSize(width: width, height: height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: WidgetPhotoFiles.maxPixelSize(of: photo, filling: pixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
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
            content: context.isPreview ? .empty : PhotoWidgetStore.loadContent(
                for: context.family, pixelSize: Self.pixelSize(in: context)
            )
        ))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<PhotoWidgetEntry>) -> Void) {
        let family = context.family
        let pixelSize = Self.pixelSize(in: context)
        Task {
            await Self.refreshWithinDeadline()
            let content = PhotoWidgetStore.loadContent(for: family, pixelSize: pixelSize)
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

    /// Without a scale it assumes 3, the largest any iPhone or iPad has.
    private static func pixelSize(in context: Context) -> CGSize {
        let scale = context.environmentVariants.displayScale?.max() ?? 3
        return CGSize(width: context.displaySize.width * scale, height: context.displaySize.height * scale)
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
        case .photo:
            // StandBy can show the widget while the phone is locked.
            if redactionReasons.contains(.privacy) {
                hiddenState
            } else {
                // The photo is the background, so this clear layer is its VoiceOver element.
                Color.clear
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(.widgetPhotoAccessibility))
                    .accessibilityAddTraits(.isImage)
                    .privacySensitive()
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        if case let .photo(image) = entry.content, !redactionReasons.contains(.privacy) {
            Image(uiImage: image)
                .resizable()
                // Clear and tinted Home Screens would paint the photo in one color.
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFill()
                .privacySensitive()
                // The clear layer above carries the photo's VoiceOver label.
                .accessibilityHidden(true)
        } else {
            Color.paeoniaWidgetBackground
        }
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
