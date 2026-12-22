import PencilKit
import SwiftUI
import UIKit

/// Reads the same App Group payload the Home Screen widget renders so the home
/// screen can show the same square drawing in its compact feature tile. This is
/// read-only local cache; it never touches canonical drawing data.
nonisolated struct HomeWidgetPreviewLoader {
    struct Content: Equatable {
        /// The rendered preview image, when a normal (non-redacted) drawing has
        /// been saved. `nil` means there is nothing to show yet, so the caller
        /// falls back to the placeholder sketch.
        var image: UIImage?
        var authorName: String?
        var savedAt: Date?
        var isRedacted = false
        /// The revision the shown drawing came from, for putting a reaction on it.
        var revisionID: String?
        /// Nothing is saved on this phone, but the couple's drawing has not been fetched
        /// since the canvas was cleared, so the tile can't yet say there is none.
        var isAwaitingSync = false
    }

    let containerURL: URL?
    let payloadPath: String
    let defaults: UserDefaults

    init(
        containerURL: URL? = PaeoniaAppGroup.containerURL,
        payloadPath: String = PaeoniaAppGroup.widgetPayloadPath,
        defaults: UserDefaults = .standard
    ) {
        self.containerURL = containerURL
        self.payloadPath = payloadPath
        self.defaults = defaults
    }

    func load() -> Content {
        var content = savedContent()
        content.isAwaitingSync = content.image == nil && !content.isRedacted
            && WidgetCanvasSyncService.isAwaitingSync(defaults: defaults)
        return content
    }

    private func savedContent() -> Content {
        guard let containerURL else {
            return Content(image: nil, authorName: nil, savedAt: nil)
        }

        let payloadURL = containerURL.appendingPathComponent(payloadPath)
        guard let data = try? WidgetProjection.read(payloadURL, in: containerURL),
              let payload = try? Self.sharedDecoder.decode(WidgetSharePayload.self, from: data),
              payload.schemaVersion == WidgetSharePayload.currentSchemaVersion,
              payload.rendererVersion == WidgetSharePayload.currentRendererVersion
        else {
            return Content(image: nil, authorName: nil, savedAt: nil)
        }

        // Honour the same privacy gate the widget uses: a redacted payload must
        // never surface the drawing, even inside the app.
        guard payload.privacyMode == .normal, !payload.isRedacted else {
            return Content(image: nil, authorName: nil, savedAt: nil, isRedacted: true)
        }

        guard !payload.contentHash.isEmpty,
              let relativePath = Self.preferredPreviewPath(in: payload.previews),
              Self.isSafeRelativePath(relativePath)
        else {
            return Content(image: nil, authorName: nil, savedAt: nil)
        }

        let imageURL = containerURL.appendingPathComponent(relativePath)
        guard let imageData = try? WidgetProjection.read(imageURL, in: containerURL),
              let image = UIImage(data: imageData) else {
            return Content(image: nil, authorName: nil, savedAt: nil)
        }
        return Content(
            image: image,
            authorName: payload.authorName?.trimmedNonEmpty,
            savedAt: payload.createdAt,
            revisionID: payload.revisionID
        )
    }

    /// Prefers the small preview (closest to the in-app card size) and falls back
    /// to any available rendition.
    static func preferredPreviewPath(in previews: [String: String]) -> String? {
        previews["systemSmall"] ?? previews["systemLarge"] ?? previews.values.sorted().first
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    private static let sharedDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

@Observable
final class HomeWidgetPreviewModel {
    /// Unknown until the first read, so the sample sketch never shows before a saved drawing.
    private(set) var content = HomeWidgetPreviewLoader.Content(
        image: nil,
        authorName: nil,
        savedAt: nil,
        isAwaitingSync: true
    )
    private var reloadTask: Task<Void, Never>?

    func reload(using loader: HomeWidgetPreviewLoader) {
        reloadTask?.cancel()
        content = loader.load()
    }

    /// Reads, decrypts, and pre-decodes the preview image off the main actor so foreground
    /// resumes and sync updates never stall Home frames.
    func reloadInBackground(using loader: HomeWidgetPreviewLoader) {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            let loaded = await Self.loadOffMain(using: loader)
            guard !Task.isCancelled, let self else { return }
            self.content = loaded
        }
    }

    @concurrent
    private nonisolated static func loadOffMain(
        using loader: HomeWidgetPreviewLoader
    ) async -> HomeWidgetPreviewLoader.Content {
        var loaded = loader.load()
        if let image = loaded.image, let prepared = image.preparingForDisplay() {
            loaded.image = prepared
        }
        return loaded
    }
}

extension EnvironmentValues {
    /// Where Home's drawing tile reads the widget's drawing. Scenarios give it a folder of their own.
    @Entry var homeWidgetPreviewLoader = HomeWidgetPreviewLoader()
}

/// A compact, tappable rendering of the couple's Home Screen widget shown on the
/// app's home screen. Tapping it opens the full drawing screen.
struct HomeWidgetCard: View {
    let coupleID: UUID?
    let partnerName: String?
    let onOpen: () -> Void

    @State private var model = HomeWidgetPreviewModel()
    @State private var showsWaiting = false
    @State private var pendingPublication: UUID?
    /// Shows the partner's canvas while they draw on it. Nil without a couple.
    /// Built when the card first appears, since `init` runs on every Home update, and again for a new couple.
    @State private var live: WidgetLiveDrawing?
    /// The couple `live` was built for.
    @State private var liveCoupleID: UUID?
    @Environment(\.homeWidgetPreviewLoader) private var loader
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(coupleID: UUID? = nil, partnerName: String? = nil, onOpen: @escaping () -> Void) {
        self.coupleID = coupleID
        self.partnerName = partnerName
        self.onOpen = onOpen
    }

    var body: some View {
        Button(action: onOpen) {
            widget
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.homeWidgetCardLabel))
        .accessibilityValue(Text(verbatim: accessibilityStatus))
        .accessibilityHint(Text(.homeWidgetCardHint))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("home.widgetDrawing")
        // Beside the card's button, not inside it, so a tap on the reaction does not open the drawing.
        // On the drawing's top leading corner, across from the photo button Home puts on the other one.
        .overlay(alignment: .topLeading) {
            WidgetDrawingReactionControl(shownRevisionID: model.content.revisionID, badgeStyle: .tileCorner)
        }
        // Before the first frame, so a saved drawing doesn't fade in over an empty canvas.
        .onAppear {
            model.reload(using: loader)
            refreshPending()
        }
        .task(id: pendingPublication) {
            showsWaiting = false
            guard let pendingPublication else { return }
            try? await Task.sleep(for: WidgetDrawingViewModel.waitingDelay)
            guard !Task.isCancelled else { return }
            showsWaiting = WidgetPendingUploadStore.shared.pendingSnapshot?.publicationID == pendingPublication
        }
        .task(id: coupleID) {
            if liveCoupleID != coupleID {
                // A room never outlives its couple, so leaving or signing out closes it.
                live?.stop()
                live = coupleID.map { WidgetLiveDrawing(coupleID: $0, spot: .place(.tab(.us)), role: .watching) }
                liveCoupleID = coupleID
            }
            // The card may have gone before this task ran, and then nothing would stop the room.
            guard !Task.isCancelled else { return }
            live?.start()
        }
        .onDisappear {
            live?.stop()
        }
        .keepsScreenAwake(live?.isShowingPartnerCanvas == true)
        // Refresh the preview the moment a sync writes a new payload, instead of
        // waiting for this card to reappear (e.g. after visiting the drawing
        // screen).
        .onReceive(NotificationCenter.default.publisher(for: .paeoniaWidgetCanvasDidUpdate)) { _ in
            model.reloadInBackground(using: loader)
            refreshPending()
        }
        .onReceive(NotificationCenter.default.publisher(for: .paeoniaWidgetUploadDidFinish)) { _ in
            refreshPending()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.reloadInBackground(using: loader)
                refreshPending()
                live?.start()
            case .background:
                live?.stop()
            default:
                break
            }
        }
    }

    private func refreshPending() {
        pendingPublication = WidgetPendingUploadStore.shared.pendingSnapshot?.publicationID
        if pendingPublication == nil { showsWaiting = false }
    }

    /// Laid out like the calendar tile beside it: the drawing as an object with no tile around
    /// it, and one line under it, in the same square.
    private var widget: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            drawingSurface
                .shadow(color: PaeoniaTileTone.plain.shadow, radius: 18, x: 0, y: 10)
                .homeTilePicture()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            header
                .multilineTextAlignment(.center)
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: model.content.image == nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: model.content.isAwaitingSync)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: live?.isShowingPartnerCanvas)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, PaeoniaSpacing.space8)
        .aspectRatio(1, contentMode: .fit)
        .contentShape(Rectangle())
    }

    /// One short line, so the drawing keeps most of the tile. It shows the partner
    /// drawing, or who drew the saved picture and when, or a prompt to draw when
    /// nothing is saved yet. The generic widget title is left out because the tile
    /// itself already says what it is.
    @ViewBuilder
    private var header: some View {
        if showsWaiting {
            headerTitle(Text(.widgetDrawingQueuedShort))
        } else if isPartnerDrawing, let partnerName {
            headerTitle(Text(.homeWidgetPartnerDrawing(partnerName)))
        } else if let savedAt = model.content.savedAt {
            HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space4) {
                if let authorName = model.content.authorName {
                    headerTitle(Text(verbatim: authorName))
                }
                Text(Self.timestampText(savedAt))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        } else {
            Text(model.content.isAwaitingSync ? .widgetDrawingTitle : .homeWidgetCta)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(model.content.isAwaitingSync ? Color.paeoniaTextSecondary : .paeoniaAccentPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
                .contentTransition(.opacity)
        }
    }

    /// The room says the partner's canvas is drawing, and `PartnerPlace` that they are still on it, since
    /// the room hears of a leave later.
    private var isPartnerDrawing: Bool {
        live?.partnerActivity == .drawing && PartnerPlace.shared.isAt(.drawing, roomSays: true)
    }

    private func headerTitle(_ text: Text) -> some View {
        text
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
    }

    /// What the line under the drawing says, for VoiceOver.
    private var accessibilityStatus: String {
        if showsWaiting { return String(localized: .widgetDrawingQueued) }
        if isPartnerDrawing, let partnerName {
            return String(localized: .homeWidgetPartnerDrawing(partnerName))
        }
        if let savedAt = model.content.savedAt {
            let when = Self.timestampText(savedAt)
            guard let authorName = model.content.authorName else {
                return when
            }
            return String(localized: .homeWidgetCardDrawnBy(authorName, when))
        }
        return String(localized: model.content.isAwaitingSync ? .commonLoading : .homeWidgetCta)
    }

    private static func timestampText(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if Calendar.current.isDateInYesterday(date) {
            return String(localized: .homeWidgetYesterday)
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder
    private var drawingSurface: some View {
        Group {
            if let live, live.isShowingPartnerCanvas {
                WidgetLiveOverlayView(live: live)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            } else if let image = model.content.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityHidden(true)
                    .transition(.opacity)
            } else if model.content.isRedacted {
                hiddenDrawing
            } else if model.content.isAwaitingSync {
                // A blank sheet of dot paper gives the drawing action a shape. The sample
                // sketch is reserved for a canvas we know is empty.
                pendingDrawing
            } else {
                Image(.placeholderSketch)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        // A raised canvas, so the sample sketch and the hidden state don't float on the map,
        // and a line drawing has as much weight as the solid calendar beside it.
        .background(.paeoniaSurfacePrimary)
        .clipShape(DrawingCanvasShape())
        .overlay { DrawingCanvasShape().stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault) }
    }
}

private extension HomeWidgetCard {
    var pendingDrawing: some View {
        Canvas { context, size in
            let step = min(size.width, size.height) / 12
            let radius = step * 0.08
            var dots = Path()
            for row in 1...11 {
                for column in 1...11 {
                    let center = CGPoint(x: CGFloat(column) * step, y: CGFloat(row) * step)
                    if hypot(center.x - size.width / 2, center.y - size.height / 2) < step * 2.4 { continue }
                    dots.addEllipse(in: CGRect(
                        x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2
                    ))
                }
            }
            context.fill(dots, with: .color(Color.paeoniaOrnament.paeoniaShade(.medium)))
        }
        .overlay {
            Image(systemName: "pencil.and.scribble")
                .resizable()
                .scaledToFit()
                .scaleEffect(0.28)
                .foregroundStyle(.paeoniaOrnament)
                .accessibilityHidden(true)
        }
        .accessibilityHidden(true)
    }

    var hiddenDrawing: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityHidden(true)
            Text(.widgetDrawingTitle)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if DEBUG
#Preview {
    HomeWidgetCard(onOpen: {})
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
}
#endif
