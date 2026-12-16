import Photos
import SwiftUI
import UIKit

/// Photos, GIFs and videos fill the screen, and the buttons float over them. A tap hides
/// the buttons and another brings them back, a pinch or a double tap zooms a photo or a
/// video, holding a Live Photo plays it, and a swipe down closes the viewer.
struct PaeoniaImageViewerOverlay: View {
    let items: [PaeoniaImageViewerItem]
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @AccessibilityPresentation(.controls) private var showsControls
    @State private var selectedItemID: String
    @State private var savedItemIDs: Set<String> = []
    @State private var isSaving = false
    @State private var savePermissionMessage: LocalizedStringResource?
    @State private var selectedPageIsZoomed = false
    @State private var failedItemIDs: Set<String> = []
    @State private var zoomControls = PaeoniaImageZoomController()
    @State private var videoTransport = PaeoniaVideoTransport()
    @State private var controlsHeight: CGFloat = 200
    @State private var bannerCenter = PaeoniaBannerCenter()
    @State private var chromeHidden = false
    @State private var dragOffset: CGFloat = 0
    @State private var isDismissing = false
    /// Resets to false when the drag ends or the system cancels it, so a cancelled
    /// drag still settles back even though `onEnded` never runs.
    @GestureState private var isDragging = false

    private static let dismissDistance: CGFloat = 120
    private static let flickDistance: CGFloat = 30
    private static let flickPredictedDistance: CGFloat = 350
    private static let fadeDistance: CGFloat = 400

    init(
        items: [PaeoniaImageViewerItem],
        initialItemID: String,
        onDismiss: @escaping () -> Void
    ) {
        self.items = items
        self.onDismiss = onDismiss
        _selectedItemID = State(initialValue: initialItemID)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                    .opacity(1 - dragProgress)
                    .ignoresSafeArea()
                if items.isEmpty {
                    Color.clear.onAppear { onDismiss() }
                } else {
                    pages.ignoresSafeArea()
                }
            }
            .overlay(alignment: .top) {
                topBar
                    .padding(.horizontal, PaeoniaSpacing.space20)
                    .padding(.top, PaeoniaSpacing.space20)
                    .partnerOverlayRegion(.avoid)
                    .modifier(ViewerChrome(isShown: showsChrome, dragProgress: dragProgress))
            }
            .overlay(alignment: .bottom) {
                bottomBar(maxHeight: geometry.size.height / 2)
                    .partnerOverlayRegion(.controls)
                    .modifier(ViewerChrome(isShown: showsChrome, dragProgress: dragProgress))
            }
        }
        .accessibilityAction(.escape) { onDismiss() }
        .onChange(of: isDragging) { _, dragging in
            if !dragging, !isDismissing { settleBack() }
        }
        .onChange(of: selectedItemID) { _, _ in
            selectedPageIsZoomed = false
        }
        .task(id: ChromeTimer(
            isPlaying: videoTransport.isPlaying, isHidden: chromeHidden, touches: videoTransport.touches
        )) {
            await hideChromeWhilePlaying()
        }
        .onChange(of: videoTransport.isPlaying) { _, isPlaying in
            // A video that ends or stops brings the buttons back, as the system player does.
            if !isPlaying, chromeHidden { withAnimation(PaeoniaMotion.stateChange) { chromeHidden = false } }
        }
        .onDisappear { videoTransport.stop() }
        .statusBarHidden()
        .paeoniaBanner(bannerCenter)
        .alert(Text(.imageViewerSavePermissionTitle), isPresented: Binding(
            get: { savePermissionMessage != nil },
            set: { if !$0 { savePermissionMessage = nil } }
        )) {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                Text(.commonOpenSettings)
            }

            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: {
            Text(savePermissionMessage ?? .imageViewerSavePermissionMessage)
        }
    }

    /// People who use assistive technology keep the buttons on screen.
    private var showsChrome: Bool {
        showsControls || !chromeHidden
    }

    private func toggleChrome() {
        guard !showsControls else { return }
        withAnimation(PaeoniaMotion.stateChange) { chromeHidden.toggle() }
    }

    /// A playing video hides the buttons after a few seconds, as the system player does.
    private func hideChromeWhilePlaying() async {
        guard videoTransport.isPlaying, !chromeHidden, !showsControls else { return }
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled else { return }
        withAnimation(PaeoniaMotion.stateChange) { chromeHidden = true }
    }

    private func bottomBar(maxHeight: CGFloat) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if videoTransport.isAvailable {
                PaeoniaVideoTransportBar(transport: videoTransport)
                    .padding(.horizontal, PaeoniaSpacing.space20)
            }
            if showsControls {
                controls(maxHeight: maxHeight)
                    .background(
                        RoundedRectangle(cornerRadius: PaeoniaRadius.radius16)
                            .fill(PaeoniaViewerStyle.controlBackground)
                    )
                    .padding(.horizontal, PaeoniaSpacing.space12)
            }
        }
        .padding(.bottom, PaeoniaSpacing.space8)
    }

    /// At large text sizes or in a short window, controls scroll within their
    /// own space while the photo stays visible above them.
    private func controls(maxHeight: CGFloat) -> some View {
        ScrollView {
            PaeoniaImageViewerControls(
                index: selectedIndex, count: items.count, zoom: zoomControls,
                previous: { changePage(by: -1) }, next: { changePage(by: 1) }
            )
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(controlsHeight, maxHeight))
    }

    private var pages: some View {
        TabView(selection: $selectedItemID) {
            ForEach(items) { item in
                page(for: item)
                    .tag(item.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .offset(y: dragOffset)
        .simultaneousGesture(
            verticalDismissGesture, including: failedItemIDs.contains(selectedItemID) ? .subviews : .all
        )
    }

    @ViewBuilder
    private func page(for item: PaeoniaImageViewerItem) -> some View {
        let isSelected = item.id == selectedItemID
        let onFailureChanged = { (failed: Bool) in pageFailureChanged(item.id, failed: failed) }
        let onZoomStateChanged = { (isZoomed: Bool) in
            if item.id == selectedItemID { selectedPageIsZoomed = isZoomed }
        }
        switch item.media {
        case let .photo(photo):
            PaeoniaImageViewerPage(
                item: item, photo: photo, isSelected: isSelected,
                zoomControls: zoomControls, onZoomStateChanged: onZoomStateChanged,
                onFailureChanged: onFailureChanged, onTap: toggleChrome
            )
        case let .animated(load):
            PaeoniaAnimatedImageViewerPage(
                item: item, loader: load, isSelected: isSelected,
                onFailureChanged: onFailureChanged, onTap: toggleChrome
            )
        case let .video(load):
            PaeoniaVideoViewerPage(
                accessibilityText: item.accessibilityText, loadFile: load, isSelected: isSelected,
                zoomControls: zoomControls, transport: videoTransport, onZoomStateChanged: onZoomStateChanged,
                onFailureChanged: onFailureChanged, onTap: toggleChrome
            )
        }
    }

    private func pageFailureChanged(_ itemID: String, failed: Bool) {
        if failed { failedItemIDs.insert(itemID) }
        else { failedItemIDs.remove(itemID) }
    }

    private var topBar: some View {
        HStack {
            PaeoniaViewerSaveButton(
                isSaving: isSaving,
                isSaved: savedItemIDs.contains(selectedItemID),
                accessibilityIdentifier: "imageViewer.save"
            ) {
                Task { await saveSelectedItem() }
            }
            Spacer()
            if items.count > 1, let selectedIndex {
                Text(.imageViewerPageCounter((selectedIndex + 1).formatted(), items.count.formatted()))
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(Capsule().fill(PaeoniaViewerStyle.controlBackground))
                    .accessibilityIdentifier("imageViewer.pageCounter")
                Spacer()
            }
            PaeoniaViewerCloseButton(accessibilityIdentifier: "imageViewer.close", action: onDismiss)
        }
        .padding(.vertical, PaeoniaSpacing.space4)
    }

    private func changePage(by offset: Int) {
        guard let index = selectedIndex, items.indices.contains(index + offset) else { return }
        zoomControls.clear()
        selectedItemID = items[index + offset].id
    }

    private var selectedIndex: Int? {
        items.firstIndex(where: { $0.id == selectedItemID })
    }
}

extension PaeoniaImageViewerOverlay {
    /// 0 at rest, 1 once the image has moved `fadeDistance` down.
    private var dragProgress: CGFloat {
        min(max(dragOffset, 0) / Self.fadeDistance, 1)
    }

    private var verticalDismissGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard !selectedPageIsZoomed, !isDismissing else { return }
                dragOffset = Self.isDownwardDrag(value.translation) ? value.translation.height : 0
            }
            .onEnded { value in
                guard !isDismissing else { return }
                let translation = value.translation
                if !selectedPageIsZoomed,
                   Self.isDownwardDrag(translation),
                   Self.shouldDismiss(
                       distance: translation.height,
                       predictedDistance: value.predictedEndTranslation.height
                   ) {
                    dismissAfterDrag()
                } else {
                    settleBack()
                }
            }
    }

    private static func isDownwardDrag(_ translation: CGSize) -> Bool {
        translation.height > 0 && translation.height > abs(translation.width)
    }

    /// A long drag dismisses. So does a short, fast flick, judged by where the
    /// drag would end if it kept its speed.
    private static func shouldDismiss(distance: CGFloat, predictedDistance: CGFloat) -> Bool {
        distance >= dismissDistance
            || (distance >= flickDistance && predictedDistance >= flickPredictedDistance)
    }

    private func settleBack() {
        guard dragOffset != 0 else { return }
        let animation: Animation = reduceMotion
            ? PaeoniaMotion.buttonPress
            : .spring(duration: PaeoniaMotion.motionSlow, bounce: 0.15)
        withAnimation(animation) { dragOffset = 0 }
    }

    /// Dismiss through the native cover immediately. Navigation does not wait for animation completion.
    private func dismissAfterDrag() {
        isDismissing = true
        var transaction = Transaction()
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) { onDismiss() }
    }
}

extension PaeoniaImageViewerOverlay {
    private func saveSelectedItem() async {
        guard let item = items.first(where: { $0.id == selectedItemID }) else { return }
        isSaving = true
        defer { isSaving = false }
        if case let .video(loadFile) = item.media {
            await saveVideo(loadFile, itemID: item.id)
            return
        }
        let data: Data?
        do {
            data = try await loadDataForSaving(item.media)
        } catch {
            guard !Task.isCancelled else { return }
            showSaveFailure(PaeoniaFailure(error))
            return
        }
        guard !Task.isCancelled else { return }
        guard let data else {
            showSaveFailure(.other)
            return
        }
        guard case let .photo(photo) = item.media, let loadClip = photo.livePhotoClip else {
            handleSaveResult(await PhotoLibrarySaver().saveImage(data), itemID: item.id, isVideo: false)
            return
        }
        let (result, savedStill) = await PhotoLibrarySaver().saveLivePhoto(data) { try await loadClip() }
        handleSaveResult(result, itemID: item.id, isVideo: false, savedStill: savedStill)
    }

    private func saveVideo(_ loadFile: @Sendable () async throws -> PaeoniaVideoFile, itemID: String) async {
        guard let fileURL = try? await loadFile().url else {
            guard !Task.isCancelled else { return }
            bannerCenter.show(.error(message: String(localized: .videoViewerSaveFailed)))
            return
        }
        handleSaveResult(await PhotoLibrarySaver().saveVideo(fileURL: fileURL), itemID: itemID, isVideo: true)
    }

    private func loadDataForSaving(_ media: PaeoniaImageViewerItem.Media) async throws -> Data? {
        switch media {
        case let .animated(load):
            return try await load()
        case let .photo(photo):
            if let raw = try await photo.saveData?() {
                return raw
            }
            let image = if let image = photo.image { image } else { try await photo.load?() }
            guard let image else { return nil }
            return await Self.encodeForPhotoLibrary(image)
        case .video:
            return nil
        }
    }

    /// Encodes off the main actor, keeping PNG when the image has transparency and
    /// using JPEG for opaque photos so Photos does not get bloated multi-megabyte PNGs.
    private nonisolated static func encodeForPhotoLibrary(_ image: UIImage) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            if hasTransparency(image) {
                return image.pngData()
            }
            return image.jpegData(compressionQuality: 0.95) ?? image.pngData()
        }.value
    }

    private nonisolated static func hasTransparency(_ image: UIImage) -> Bool {
        guard let alphaInfo = image.cgImage?.alphaInfo else { return false }
        switch alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return false
        }
    }

    private func handleSaveResult(
        _ result: PhotoLibrarySaveResult, itemID: String, isVideo: Bool, savedStill: Bool = false
    ) {
        switch result {
        case .saved:
            savedItemIDs.insert(itemID)
            bannerCenter.show(.info(
                message: String(localized: savedStill ? .imageViewerSavedStill : .imageViewerSaved),
                systemImage: "square.and.arrow.down"
            ))
        case .permissionDenied:
            switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
            case .denied:
                savePermissionMessage = isVideo
                    ? .videoViewerSavePermissionMessage : .imageViewerSavePermissionMessage
            case .restricted:
                bannerCenter.show(.error(message: String(localized: .imageViewerSaveRestricted)))
            default:
                showSaveFailure(.other, isVideo: isVideo)
            }
        case .failed:
            showSaveFailure(.other, isVideo: isVideo)
        }
    }

    private func showSaveFailure(_ failure: PaeoniaFailure, isVideo: Bool = false) {
        let message: LocalizedStringResource = if failure == .offline {
            .imageViewerSaveOffline
        } else {
            isVideo ? .videoViewerSaveFailed : .imageViewerSaveFailed
        }
        bannerCenter.show(.error(message: String(localized: message), timing: .forFailure(failure)))
    }
}

extension View {
    func paeoniaImageViewer(selection: Binding<PaeoniaImageViewerSelection?>) -> some View {
        fullScreenCover(item: selection) { viewerSelection in
            PaeoniaImageViewerOverlay(
                items: viewerSelection.items,
                initialItemID: viewerSelection.initialItemID
            ) {
                selection.wrappedValue = nil
            }
            // Keep the underlying screen visible as the dragged backdrop fades.
            .presentationBackground(.clear)
        }
    }
}

/// Fades the viewer's buttons out while a tap has hidden them, and as a swipe down
/// closes the viewer.
private struct ViewerChrome: ViewModifier {
    let isShown: Bool
    let dragProgress: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 - dragProgress : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(true, isEnabled: !isShown)
    }
}

/// Restarts the timer that hides the buttons while a video plays.
private struct ChromeTimer: Hashable {
    let isPlaying: Bool
    let isHidden: Bool
    let touches: Int
}
