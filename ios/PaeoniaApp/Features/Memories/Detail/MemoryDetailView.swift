import AppIntents
import SwiftUI
import UIKit

/// A single memory, in full. Photos, both partners' notes, and the actions that change
/// it through the edit sheet or delete confirmation. The record is re-read from the
/// view model by id so the screen always reflects the latest local state and dismisses
/// itself once the memory is deleted.
struct MemoryDetailView: View {
    let memoryID: UUID
    let currentUserID: UUID?
    let viewModel: MemoriesViewModel
    let mediaImageProvider: (any MemoryMediaImageProviding)?

    @Environment(\.dismiss) private var dismiss
    /// Names the visit the memory was made for. Nil leaves the visit out.
    @Environment(VisitsViewModel.self) private var visits: VisitsViewModel?
    /// Says which photo the partner has on screen. Nil leaves the partner's face off the photos.
    @Environment(PartnerPresenceModel.self) private var presence: PartnerPresenceModel?
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The memory as it was when the edit sheet opened, and the sheet's item, so the sheet is
    /// built from it. Saving compares against it, so only what the person changed is sent, and
    /// the sheet keeps using it if the memory is deleted mid-edit so the typed text stays on screen.
    @State private var editing: EditedMemory?
    /// The memory the delete alert asks about, as it was when the alert opened. If it joins the
    /// partner's memory for its visit before the person confirms, the screen behind shows that
    /// memory, and the delete still acts on this one.
    @State private var deleting: MemoryRecord?
    @State private var imageViewerSelection: PaeoniaImageViewerSelection?
    /// The media asset id of the photo the carousel shows. Nil shows the first.
    @State private var shownPhotoID: UUID?

    init(
        memoryID: UUID,
        currentUserID: UUID?,
        viewModel: MemoriesViewModel,
        mediaImageProvider: (any MemoryMediaImageProviding)? = MemoryMediaImageProviderFactory.shared
    ) {
        self.memoryID = memoryID
        self.currentUserID = currentUserID
        self.viewModel = viewModel
        self.mediaImageProvider = mediaImageProvider
    }

    private var record: MemoryRecord? {
        viewModel.record(for: memoryID)
    }

    var body: some View {
        Group {
            if record?.snapshot.isUnavailable == true {
                Text(.memoriesUnavailableHere)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .padding()
            } else if let record {
                content(for: record)
            } else if let failure = viewModel.loadFailure {
                PaeoniaScreenScroll {
                    PaeoniaLoadFailureView(failure: failure, offlineMessage: .commonLoadOfflineMessage) {
                        Button { Task { await viewModel.load() } } label: { Text(.commonTryAgain) }
                            .buttonStyle(PaeoniaSecondaryButtonStyle())
                    }
                    .contentMargins(for: .container, edges: .horizontal)
                }
            } else {
                // The memory was deleted (or never loaded); fall back to a blank surface
                // while the dismiss below takes effect.
                Color.paeoniaBackgroundPrimary
            }
        }
        .background(.paeoniaBackgroundPrimary)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarMenu }
        .onChange(of: record?.snapshot.isUnavailable) { _, unavailable in
            guard unavailable == true else { return }
            deleting = nil
            imageViewerSelection = nil
            shownPhotoID = nil
        }
        .onChange(of: record == nil) { _, isGone in
            guard isGone else { return }
            // Closing the screen now would also close the edit sheet and drop the
            // unsaved text. The sheet stays open and explains instead.
            if editing == nil { dismiss() }
        }
        .sheet(item: $editing, onDismiss: closeAfterRemoval) { editing in
            ExistingMemoryEditor(record: editing.record, currentUserID: currentUserID, viewModel: viewModel)
        }
        .alert(
            Text(.memoriesDeleteTitle),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { asked in
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                Task { await viewModel.deleteMemory(asked) }
            } label: {
                Text(.memoriesDeleteAction)
            }
        } message: { _ in
            Text(.memoriesDeleteMessage)
        }
        .paeoniaImageViewer(selection: $imageViewerSelection)
        .modifier(MemoryCelebration(memoryID: memoryID, viewModel: viewModel))
        .reportsMemoryPhoto(record.flatMap(shownPhoto(of:)))
        .memoryOnScreenForSiri(
            record?.snapshot.memoryID ?? memoryID, title: record?.snapshot.title, viewModel: viewModel,
            shownPhotoID: $shownPhotoID
        )
    }

    private func content(for record: MemoryRecord) -> some View {
        let hasMedia = !visibleMedia(for: record).isEmpty
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if hasMedia {
                        photoGallery(
                            for: record,
                            in: MemoryDetailViewport(
                                size: proxy.size, topInset: proxy.safeAreaInsets.top,
                                margins: proxy.contentMargins(for: .container, edges: .horizontal)
                            )
                        )
                        .partnerOverlayRegion(.avoid)
                    }
                    details(for: record)
                }
            }
            .partnerOverlayScrollContent()
            .scrollEdgeEffectHidden(hasMedia, for: .top)
        }
        // The photos start at the top of the screen, under the status bar and the bar's buttons.
        .ignoresSafeArea(.container, edges: hasMedia ? .top : [])
    }

    private func details(for record: MemoryRecord) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            header(for: record)

            if let summary = record.snapshot.call?.summary() {
                Text(summary)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let body = visibleBody(of: record.snapshot.partnerNote) {
                noteBlock(title: .memoriesDetailPartnerNote, body: body)
            }

            yourNoteSection(for: record)

            MemoryCommentsSection(record: record, viewModel: viewModel)
        }
        // A note or photo the partner adds, or an edit saved from the sheet, fades in while
        // the rest makes room. Nothing changes on the first frame, so the zoom stays the
        // only entrance.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: MemoryDetailShown(record.snapshot))
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: visit(for: record)?.dateRangeText())
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space32)
        .paeoniaReadableWidth()
    }

    /// The photos edge to edge and as tall as 9:16, the shape of a phone's camera and of a call,
    /// fading at the bottom into the title under them.
    private func photoGallery(for record: MemoryRecord, in viewport: MemoryDetailViewport) -> some View {
        let mediaItems = visibleMedia(for: record)
        let height = viewport.photoHeight
        let selection = Binding<UUID?>(
            get: { shownPhotoID ?? mediaItems.first?.mediaAssetID },
            set: { shownPhotoID = $0 }
        )
        return TabView(selection: selection) {
            ForEach(mediaItems, id: \.memoryMediaID) { media in
                photoMenu(for: media, height: height) {
                    MemoryMediaImageView(
                        media: media.media, context: media.mediaContext, motionAssetID: media.motionAssetID,
                        isShown: selection.wrappedValue == media.mediaAssetID,
                        accessibilityText: media.accessibilityText, provider: mediaImageProvider,
                        height: height, cornerRadius: 0, letterboxes: true, badgeInsets: viewport.badgeInsets,
                        onTapImage: { mediaAssetID, image in
                            presentImageViewer(mediaAssetID, preview: image, mediaItems: mediaItems)
                        }
                    )
                }
                // In the page, under the page dots, and outside the menu's preview of the photo.
                .overlay(alignment: .bottom) { MemoryPhotoFade() }
                .accessibilityIdentifier("memory.photo.\(media.mediaAssetID.uuidString)")
                .accessibilityAction(named: Text(.memoriesPhotoSave)) {
                    Task { await viewModel.saveToLibrary(media) }
                }
                .tag(Optional(media.mediaAssetID))
                // Siri knows photos only.
                .appEntityIdentifier(media.isVideo ? nil : EntityIdentifier(
                    for: MemoryPhotoEntity.self, identifier: .saved(mediaAssetID: media.mediaAssetID)
                ))
            }
        }
        .tabViewStyle(.page(indexDisplayMode: mediaItems.count > 1 ? .automatic : .never))
        // Clear of the bar's buttons and of the fade with the page dots.
        .overlay {
            partnerMarker(memoryID: record.snapshot.memoryID, shownPhotoID: selection.wrappedValue, in: mediaItems)
                .padding(.top, viewport.topInset)
                .padding(.bottom, MemoryPhotoFade.height / 2)
        }
        .frame(height: height)
    }

    /// Pressing and holding a Live Photo plays it in the menu's preview, as in the Photos app.
    @ViewBuilder
    private func photoMenu(
        for media: MemoryMediaSnapshot, height: CGFloat, @ViewBuilder photo: () -> some View
    ) -> some View {
        if let motionAssetID = media.motionAssetID {
            photo().contextMenu {
                savePhotoButton(for: media)
            } preview: {
                MemoryLivePhotoPreview(
                    media: media, motionAssetID: motionAssetID, provider: mediaImageProvider,
                    carouselHeight: height
                )
            }
        } else {
            photo().contextMenu {
                savePhotoButton(for: media)
            }
        }
    }

    private func savePhotoButton(for media: MemoryMediaSnapshot) -> some View {
        Button {
            Task { await viewModel.saveToLibrary(media) }
        } label: {
            Label { Text(.memoriesPhotoSave) } icon: { Image(systemName: "square.and.arrow.down") }
        }
    }

    /// The person's own note, or a quiet prompt to add one when they haven't yet.
    @ViewBuilder
    private func yourNoteSection(for record: MemoryRecord) -> some View {
        if let body = visibleBody(of: record.snapshot.ownNote) {
            noteBlock(title: .memoriesDetailYourNote, body: body)
        } else {
            // Plain, so the icon starts on the same edge as the notes' text.
            Button {
                openMemoryEditor()
            } label: {
                Label {
                    Text(.memoriesDetailAddNote)
                } icon: {
                    Image(systemName: "square.and.pencil").accessibilityHidden(true)
                }
                .font(PaeoniaTypography.body.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
        }
    }

    private func noteBlock(title: LocalizedStringResource, body: String) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)

            Text(body)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

}

extension MemoryDetailView {
    @ToolbarContentBuilder
    private var toolbarMenu: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    openMemoryEditor()
                } label: {
                    Label { Text(.memoriesDetailEditMemory) } icon: { Image(systemName: "pencil") }
                }

                Button(role: .destructive) {
                    deleting = record
                } label: {
                    Label { Text(.memoriesDetailDelete) } icon: { Image(systemName: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .accessibilityLabel(Text(.memoriesDetailMenu))
            }
            .accessibilityIdentifier("memories.detail.menu")
            .disabled(record?.snapshot.isUnavailable != false)
        }
    }

    // MARK: - Actions

    private func openMemoryEditor() {
        guard let record else { return }
        editing = EditedMemory(record: record)
    }

    /// After the sheet closes on a memory that was deleted, there is nothing left to
    /// show, so leave the detail screen.
    private func closeAfterRemoval() {
        if record == nil { dismiss() }
    }
}

extension MemoryDetailView {
    /// Opens the full-screen viewer on the tapped photo, with every photo of the memory
    /// to swipe through. Each page loads the full-resolution photo itself; the carousel
    /// only holds smaller copies. A video plays in its own viewer, so it is left out.
    private func presentImageViewer(_ initialMediaAssetID: UUID?, preview: UIImage, mediaItems: [MemoryMediaSnapshot]) {
        guard let initialMediaAssetID else { return }
        let provider = mediaImageProvider
        let items = mediaItems.filter { !$0.isVideo }.map { media in
            let mediaAssetID = media.mediaAssetID
            return PaeoniaImageViewerItem(
                id: mediaAssetID, loadingPreview: mediaAssetID == initialMediaAssetID ? preview : nil,
                accessibilityText: PhotoDescription.label(media.accessibilityText),
                saveDataLoader: { await provider?.imageData(for: mediaAssetID, context: media.mediaContext) },
                livePhotoClip: media.motionAssetID.map {
                    MemoryLivePhotoMotion.clip(for: $0, context: media.mediaContext)
                }
            ) {
                guard let data = await provider?.imageData(
                    for: mediaAssetID, context: media.mediaContext
                ) else { return nil }
                return await MemoryImageDecoding.downsample(
                    data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
                )
            }
        }
        imageViewerSelection = PaeoniaImageViewerSelection(items: items, initialItemID: initialMediaAssetID.uuidString)
    }
}

private struct EditedMemory: Identifiable {
    let record: MemoryRecord
    var id: UUID { record.snapshot.memoryID }
}

// MARK: - Derived

extension MemoryDetailView {
    private static let widestPillReactions = [
        EmojiReaction(userID: UUID(), emoji: "😂"), EmojiReaction(userID: UUID(), emoji: "😍")
    ]

    private func header(for record: MemoryRecord) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            Group {
                if let place = record.snapshot.place {
                    Text(verbatim: "\(dayStartUTC(for: record).formatted(MemoryDateStyle.long)) · \(place.nameAndCity)")
                } else {
                    Text(dayStartUTC(for: record), format: MemoryDateStyle.long)
                }
            }
            .font(.subheadline.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(.paeoniaMemory)
            .fixedSize(horizontal: false, vertical: true)

            if let visit = visit(for: record) {
                Text(.memoriesDetailVisit(visit.dateRangeText()))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }

            titleAndReaction(for: record)
        }
        .accessibilityElement(children: .contain)
    }

    private func titleAndReaction(for record: MemoryRecord) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space8))
        return layout {
            if let title = record.snapshot.title?.trimmedNonEmpty {
                Text(verbatim: title)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }

            // The reaction is on the whole memory, so it sits with its title. Its slot is as wide
            // as a pill with two emoji, so a reaction that widens the pill never re-wraps the title.
            ZStack(alignment: .topTrailing) {
                ReactionEmojis(reactions: Self.widestPillReactions, font: .callout)
                    .reactionPill(isInteractive: false)
                    .hidden()
                    .accessibilityHidden(true)
                ReactionControl(target: .memory(record.snapshot.memoryID))
            }
        }
    }

    /// The partner's face over the photos while they have this memory open too. A tap on it at
    /// the edge scrolls to the photo they look at.
    private func partnerMarker(
        memoryID: UUID, shownPhotoID shown: UUID?, in mediaItems: [MemoryMediaSnapshot]
    ) -> some View {
        let partnerPhotoID = presence?.partnerPhoto(in: memoryID)
        return MemoryPartnerPhotoMarker(
            position: MemoryPartnerPhotoPosition(
                partnerPhotoID: partnerPhotoID, shownPhotoID: shown, photoIDs: mediaItems.map(\.mediaAssetID)
            ),
            partnerName: chatContext.participants.partnerName,
            partnerPhotoAssetID: chatContext.participants.partnerProfilePhotoAssetID
        ) {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { shownPhotoID = partnerPhotoID }
        }
    }

    private func visit(for record: MemoryRecord) -> Visit? {
        visits?.state.visits.first { $0.id == record.snapshot.visitID }
    }

    /// The photo the carousel shows, which the partner sees this person on. Nil without photos.
    private func shownPhoto(of record: MemoryRecord) -> MemoryPhotoPlace? {
        let photoIDs = visibleMedia(for: record).map(\.mediaAssetID)
        guard let photoID = shownPhotoID.flatMap({ photoIDs.contains($0) ? $0 : nil }) ?? photoIDs.first
        else { return nil }
        return MemoryPhotoPlace(memoryID: record.snapshot.memoryID, mediaAssetID: photoID)
    }

    private func visibleMedia(for record: MemoryRecord) -> [MemoryMediaSnapshot] {
        record.snapshot.media.filter(\.isVisible).sortedForMemoryDisplay()
    }

    private func visibleBody(of note: MemoryNoteSnapshot?) -> String? {
        note?.visibleBody
    }

    private func dayStartUTC(for record: MemoryRecord) -> Date {
        MemoryTimeline.parseLocalDate(record.snapshot.memoryDate) ?? record.snapshot.createdAt
    }
}

/// What a memory's page shows, so a sync that only moves timestamps or revisions animates nothing.
private struct MemoryDetailShown: Equatable {
    let title: String?
    let memoryDate: String
    let place: MemoryPlace?
    let ownNote: String?
    let partnerNote: String?
    let mediaAssetIDs: [UUID]
    let call: MemoryCall?

    init(_ snapshot: MemorySnapshot) {
        title = snapshot.title
        memoryDate = snapshot.memoryDate
        place = snapshot.place
        ownNote = snapshot.ownNote?.visibleBody
        partnerNote = snapshot.partnerNote?.visibleBody
        mediaAssetIDs = snapshot.visibleMediaAssetIDs
        call = snapshot.call
    }
}
