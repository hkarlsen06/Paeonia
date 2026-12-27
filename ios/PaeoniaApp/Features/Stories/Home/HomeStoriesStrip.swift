import SwiftUI

/// True while the note screen is open over Home. It has a clear background and flies the
/// avatar back to where it left, so Home keeps still under its keyboard (`HomeMapLayout`).
struct HomeNoteIsOpenKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// The two partners at the top of Home. A ring around an avatar means there is a story
/// from the last day: bright while the partner's is new to you, quiet once you opened it.
/// Your own avatar opens your stories, and a separate button adds one. A thought bubble over an
/// avatar holds that person's note, and your own bubble opens the note editor. Each marker
/// reserves room for its note, decoration and one story action.
struct HomeStoriesStrip: View {
    let viewModel: StoriesViewModel
    let people: StoryPeople
    var avatarSize: CGFloat = 72
    /// How much bigger than on the map `avatarSize` and `middle` are. The bubbles and the pills keep their size.
    var scale: CGFloat = 1
    /// Both the preview and the compact map card keep the header's portrait positions.
    var matchesMapRow = false
    /// Places the two avatars itself, as the map does on Home. Nil lays them out in a row.
    /// Placed avatars leave out the names.
    var arrange: ((_ own: AnyView, _ partner: AnyView) -> AnyView)?
    /// In the row, a view between the two avatars, centered on them, such as the heart.
    var middle: AnyView?
    /// When the partner's place on the map was recorded, for the sheet about them. Nil without one.
    var partnerLocationCapturedAt: Date?
    /// What the markers take up here, and with the photos at the map's size.
    var onMarkerMeasurements: (_ here: StoryMarkerMeasurements, _ onMap: StoryMarkerMeasurements) -> Void = { _, _ in }

    @State private var viewer: StoryViewerContent?
    @State private var composer: StoryComposerSession?
    /// A story went from the composer, so its wave plays once the composer has closed.
    @State private var hasPostedStory = false
    @State private var openNote: OpenNote?
    private final class AvatarFrameBox {
        var own: CGRect = .zero
        var partner: CGRect = .zero
    }

    /// Both avatars on screen, so the note screen and story viewer can fly them from here
    /// without mutating `@State` on every 120 Hz scroll frame.
    @State private var avatarFrames = AvatarFrameBox()
    /// The viewer's Add button closes it first, then the composer opens.
    @State private var composesAfterViewer = false
    @State private var isStyling = false
    /// The viewer, the composer or a note covers Home. Home hears it a moment after the cover
    /// opens or closes. Told in the same update, Home's own update opened the cover again, this
    /// time with the system's slide that `withoutCoverSlide` had turned off.
    @State private var isStoryOpen = false
    @State private var ownSize: CGSize = .zero
    @State private var partnerSize: CGSize = .zero
    @State private var ownNoteHeight: CGFloat = 0
    @State private var partnerNoteHeight: CGFloat = 0
    /// The room under the partner's portrait for when they were last in the app, also while nothing shows there.
    @State var partnerLastInAppHeight: CGFloat = 0
    /// The Busy bubble under your own portrait while you show as busy.
    @State private var ownStatusHeight: CGFloat = 0
    @AccessibilityPresentation(.controls) var showsControls
    @Environment(\.avatarStyling) private var avatarStyling
    @Environment(PartnerStatusModel.self) var partnerStatusModel: PartnerStatusModel?
    @Environment(\.screenWave) private var screenWave
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    /// A marker's width in the row at accessibility sizes, so its name and the add button fit
    /// on one line. 66 points at the default size is about 220 at the largest.
    @ScaledMetric(relativeTo: .caption) private var accessibleRowMarkerWidth: CGFloat = 66

    var body: some View {
        // Stories leave Home a day after they were posted, so the rings follow the clock.
        MinuteView { now in
            row(now: now)
        }
        .alignmentGuide(.storyPillsBottom) { [roomBelowPills] in $0.height - roomBelowPills }
        .onChange(of: markerMeasurements) { _, measurements in
            onMarkerMeasurements(measurements, markerMeasurements(smaller: avatarSize - avatarSize / scale))
        }
        .fullScreenCover(item: $viewer, onDismiss: openComposerAfterViewer) { content in
            StoryViewer(
                content: content,
                people: people,
                viewModel: viewModel,
                onAddStory: { composesAfterViewer = true },
                removeCover: { removeCover(content) }
            )
            .analyticsScreen("story_viewer")
            .presentationBackground(.clear)
        }
        // A story push opens its story. The deep link reads the stories before it asks.
        .onChange(of: viewModel.openRequest, initial: true) { _, request in
            openRequestedStory(request)
        }
        // The "Post a story" row on Home's things to try.
        .onChange(of: viewModel.isComposerRequested, initial: true) { _, isRequested in
            guard isRequested else { return }
            viewModel.consumeComposerRequest()
            openComposer()
        }
        // Clear behind, so Home shows as a swipe from the left edge moves the composer away.
        .fullScreenCover(item: $composer, onDismiss: playPostedWave) { session in
            if session.isCurrent {
                StoryComposerView(destination: session, partnerName: people.partnerName) {
                    hasPostedStory = true
                }
                .onDisappear { session.finish() }
                .analyticsScreen("story_composer")
                .presentationBackground(.clear)
            }
        }
        .onChange(of: viewModel.composerID) { _, id in
            if composer?.id != id { composer = nil }
        }
        .sheet(isPresented: $isStyling) {
            if let avatarStyling {
                NavigationStack {
                    AvatarDecorationPicker(
                        model: avatarStyling, name: people.currentName, photoAssetID: people.currentPhotoAssetID,
                        isSheet: true
                    )
                }
            }
        }
        // The note screen flies the avatar between Home and the middle of the screen both
        // ways, so the cover appears and leaves without animation.
        .fullScreenCover(item: $openNote) { open in
            StoryNoteScreen(
                mode: open.mode,
                viewModel: viewModel,
                people: people,
                sourceFrame: open.sourceFrame
            ) {
                withoutCoverSlide { openNote = nil }
            }
            .analyticsScreen("story_note")
            .presentationBackground(.clear)
        }
        .onChange(of: viewer != nil || composer != nil || openNote != nil) { _, covers in
            Task { isStoryOpen = covers }
        }
        // Keeps what the partner's status badge says, whose sheet covers Home too.
        .transformPreference(HomeIsCoveredKey.self) { covered in
            covered = covered || isStoryOpen || isStyling
        }
        // Wait for the same handoff before changing Home's keyboard inset.
        // Updating the presenter immediately can add a second slide to the cover.
        .preference(key: HomeNoteIsOpenKey.self, value: isStoryOpen && openNote != nil)
    }

    /// Opens the story a push named. A story that left Home opens alone in the archive style.
    /// A story that is gone ends the request without opening anything.
    private func openRequestedStory(_ request: StoryOpenRequest?) {
        guard let request else { return }
        defer { viewModel.consumeOpenRequest() }
        guard let story = viewModel.stories.first(where: { $0.id == request.storyID }) else { return }
        let onHome = StoryTimeline.onHome(viewModel.stories, author: story.authorUserID, at: Date())
        // The pushed story replaces any story still closing, so that one's Add no longer leads anywhere.
        composesAfterViewer = false
        if let index = onHome.firstIndex(where: { $0.id == story.id }) {
            viewer = StoryViewerContent(
                stories: onHome, startIndex: index, mode: .home, showsReplies: request.showsReplies
            )
        } else {
            viewer = StoryViewerContent(
                stories: [story], startIndex: 0, mode: .archive, showsReplies: request.showsReplies
            )
        }
    }

    /// The note screen's mode and where the avatar was, captured when it opens.
    private struct OpenNote: Identifiable {
        let id = UUID()
        let mode: StoryNoteScreen.Mode
        let sourceFrame: CGRect
    }

    /// A wave from a cover would play under it, so the story's wave waits for the composer to
    /// close and rings out from your avatar, which now shows the new story. It starts a beat
    /// later: starting the wave holds the app for about a tenth of a second, and right as the
    /// cover closes, the composer's last frames had not reached the screen yet, so it stopped
    /// short of the edge until the wave began. A touch in that beat means the person has moved on.
    private func playPostedWave() {
        guard hasPostedStory else { return }
        hasPostedStory = false
        let interaction = AppInteraction.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard interaction == AppInteraction.generation,
                  screenWave(from: avatarFrames.own, style: .storyPosted)
            else {
                PaeoniaHaptics.storyShared()
                return
            }
        }
    }

    private func showNote(_ mode: StoryNoteScreen.Mode, from sourceFrame: CGRect) {
        let open = OpenNote(mode: mode, sourceFrame: sourceFrame)
        withoutCoverSlide { openNote = open }
    }

    /// Opens the viewer out of the avatar at `frame`. It slides up instead under Reduce Motion
    /// and VoiceOver, and before the avatar has been measured.
    private func openViewer(_ content: StoryViewerContent, from frame: CGRect) {
        guard let source = StoryViewerSource(frame: frame, cornerRadius: frame.width / 2),
              !reduceMotion, !voiceOverEnabled else {
            viewer = content
            return
        }
        var content = content
        content.source = source
        withoutCoverSlide { viewer = content }
    }

    /// A story push can open another story while one shrinks away, so only the one that asked goes.
    private func removeCover(_ content: StoryViewerContent) {
        guard viewer?.id == content.id else { return }
        withoutCoverSlide { viewer = nil }
    }

    private func row(now: Date) -> some View {
        let own = StoryTimeline.onHome(viewModel.stories, author: people.currentUserID, at: now)
        let partner = StoryTimeline.onHome(viewModel.stories, author: people.partnerUserID, at: now)
        let partnerRing = StoryTimeline.partnerRing(viewModel.stories, partner: people.partnerUserID, at: now)
        let snapshot = StoriesSnapshot(stories: viewModel.stories, notes: viewModel.notes)
        let ownView = ownAvatar(own, note: snapshot.note(of: people.currentUserID, at: now))
        let partnerView = partnerAvatar(
            partner, ring: partnerRing, note: snapshot.note(of: people.partnerUserID, at: now)
        )
        return Group {
            if let arrange {
                // Map coordinates locate the portrait, independent of controls below it.
                let alignment = Alignment(horizontal: .center, vertical: .storyAvatarMiddle)
                arrange(
                    AnyView(ownView.frame(height: portraitDiameter, alignment: alignment)),
                    AnyView(partnerView.frame(height: portraitDiameter, alignment: alignment))
                )
            } else if dynamicTypeSize.isAccessibilitySize {
                // Side by side while the wider markers fit, as on a wide iPad, and one
                // above the other on a phone.
                ViewThatFits(in: .horizontal) {
                    sideBySide(ownView, partnerView)
                    VStack(spacing: PaeoniaSpacing.space24) {
                        ownView
                        if let middle { middle }
                        partnerView
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                sideBySide(ownView, partnerView)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func sideBySide(_ own: some View, _ partner: some View) -> some View {
        if matchesMapRow {
            heldTogether(own, partner, decorations: avatarStyling?.decorations ?? CoupleAvatarDecorations())
        } else {
            // Room for both note bubbles.
            HStack(
                alignment: .storyAvatarMiddle,
                spacing: StoryNoteBubble.maxWidth - avatarSize + PaeoniaSpacing.space8
            ) {
                own
                partner
            }
        }
    }

    private var markerMeasurements: StoryMarkerMeasurements { markerMeasurements() }

    private func markerMeasurements(smaller: CGFloat = 0) -> StoryMarkerMeasurements {
        let decorations = avatarStyling?.decorations ?? CoupleAvatarDecorations()
        var both = measurements(
            size: ownSize, noteHeight: ownNoteHeight, decoration: decorations.own, smaller: smaller
        )
        both.include(measurements(
            size: partnerSize, noteHeight: partnerNoteHeight, decoration: decorations.partner, smaller: smaller
        ))
        both.heartReach = heartReach(decorations, smaller: smaller)
        return both
    }
}

extension HomeStoriesStrip {
    private func ownAvatar(_ stories: [Story], note: StoryNote?) -> some View {
        let decoration = avatarStyling?.decorations.own ?? .none
        return VStack(spacing: 0) {
            noteSpace(note?.text, decoration: decoration)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ownNoteHeight = $0 }
            ownAvatarButton(stories)
                .overlay(alignment: .top) {
                    statusSlot(decoration: decoration) {
                        OwnBusyBadge { ownStatusHeight = $0 }
                    }
                }
                .alignmentGuide(.storyAvatarMiddle) { $0[VerticalAlignment.center] }
                .storyNoteBubble(clearance: noteClearance(decoration)) {
                    Button {
                        showNote(.edit(current: note), from: avatarFrames.own)
                    } label: {
                        StoryNoteBubble(text: note?.text, width: noteWidth(decoration))
                    }
                    .buttonStyle(.paeoniaPressableRow)
                    .accessibilityLabel(Text(ownNoteLabel(note)))
                    .modifier(overFace(decoration))
                }
            addButton
                .modifier(underFace(decoration))
                .padding(.top, pillClearance(decoration, below: ownStatusHeight))
            if arrange == nil, showsControls {
                name(Text(.storiesHomeYourStory))
                    .padding(.top, PaeoniaSpacing.space8)
            }
        }
        .frame(width: markerWidth(decoration))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { ownSize = $0 }
    }

    func markerWidth(_ decoration: AvatarDecoration) -> CGFloat {
        markerWidth(decoration, avatarSize: avatarSize)
    }

    func markerWidth(_ decoration: AvatarDecoration, avatarSize: CGFloat) -> CGFloat {
        let outset = max(StoryRingAvatar.ringGap, avatarSize * decoration.outset)
        let width = max(StoryNoteBubble.maxWidth, avatarSize + 2 * outset)
        guard dynamicTypeSize.isAccessibilitySize else { return width }
        let accessibleWidth = max(width, avatarSize + 2 * PaeoniaSpacing.space32)
        // Keep the preview side by side through the first location update.
        return matchesMapRow ? accessibleWidth : max(accessibleWidth, accessibleRowMarkerWidth)
    }

    /// Opens your stories, or the composer when you have none.
    private func ownAvatarButton(_ stories: [Story]) -> some View {
        Button {
            if stories.isEmpty {
                openComposer()
            } else {
                openViewer(StoryViewerContent(stories: stories, startIndex: 0, mode: .home), from: avatarFrames.own)
            }
        } label: {
            StoryRingAvatar(
                mediaAssetID: people.currentPhotoAssetID,
                name: people.currentName,
                tint: .paeoniaMe,
                ring: stories.isEmpty ? .noStory : .seen,
                size: avatarSize,
                decoration: avatarStyling?.decorations.own ?? .none
            )
            .modifier(StoryFace())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { avatarFrames.own = $0 }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(stories.isEmpty ? .storiesHomeAddAccessibility : .storiesHomeYourStory))
        .accessibilityValue(Text((avatarStyling?.decorations.own ?? .none).title))
        .accessibilityIdentifier("stories.own")
        .contextMenu {
            if avatarStyling != nil {
                Button { isStyling = true } label: {
                    Label { Text(.avatarDecorationTitle) } icon: { Image(systemName: "person.crop.circle") }
                }
            }
        }
    }

    private var addButton: some View {
        Button {
            openComposer()
        } label: {
            // Let the one-word action keep its width in the preview row and on the map.
            Label { Text(.storiesHomeAddButton).fixedSize() } icon: { Image(systemName: "camera.fill") }
                .modifier(StoryBadgeStyle())
                .frame(
                    minWidth: PaeoniaSpacing.compactButtonHeight,
                    minHeight: PaeoniaSpacing.compactButtonHeight,
                    alignment: .top
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(.storiesHomeAddAccessibility))
        .accessibilityIdentifier("stories.add")
    }

    private func partnerAvatar(_ stories: [Story], ring: StoryRingState, note: StoryNote?) -> some View {
        let decoration = avatarStyling?.decorations.partner ?? .none
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                if let note {
                    noteSpace(note.text, decoration: decoration)
                } else {
                    Color.clear.frame(height: decoration.noteClearance(photoSize: avatarSize))
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { partnerNoteHeight = $0 }
            partnerAvatarButton(stories, ring: ring, decoration: decoration)
                .overlay(alignment: .top) { partnerStatus(decoration, hasStory: !stories.isEmpty) }
                .storyNoteBubble(clearance: noteClearance(decoration)) {
                    if let note {
                        Button {
                            showNote(.read(note), from: avatarFrames.partner)
                        } label: {
                            StoryNoteBubble(text: note.text, width: noteWidth(decoration))
                        }
                        .buttonStyle(.paeoniaPressableRow)
                        .accessibilityLabel(Text(.storiesNotePartnerAccessibility(people.partnerName, note.text)))
                        .modifier(StoryMarkerLabel())
                        .modifier(overFace(decoration))
                    }
                }
            if arrange == nil, showsControls {
                name(Text(people.partnerName))
                    .padding(.top, PaeoniaSpacing.space8)
            }
        }
        .frame(width: markerWidth(decoration))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { partnerSize = $0 }
    }

    /// The partner's portrait and action row form one story button. Without a story, the status badge
    /// over the portrait opens what the partner has right now.
    @ViewBuilder
    private func partnerAvatarButton(
        _ stories: [Story], ring: StoryRingState, decoration: AvatarDecoration
    ) -> some View {
        let content = VStack(spacing: 0) {
            StoryRingAvatar(
                mediaAssetID: people.partnerPhotoAssetID,
                name: people.partnerName,
                tint: .paeoniaPartner,
                ring: ring,
                size: avatarSize,
                decoration: decoration
            )
            .modifier(StoryFace())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { avatarFrames.partner = $0 }
            .alignmentGuide(.storyAvatarMiddle) { $0[VerticalAlignment.center] }
            StoryStatusBadge(ring: ring == .noStory ? .seen : ring)
                .modifier(StoryMarkerLabel())
                .modifier(underFace(decoration))
                .opacity(ring == .noStory ? 0 : 1)
                .frame(minHeight: pillMinHeight(ring), alignment: .top)
                .padding(.top, pillClearance(decoration, below: ring == .noStory ? 0 : partnerLastInAppHeight))
        }
        .frame(width: markerWidth(decoration))
        .contentShape(Rectangle())
        if stories.isEmpty {
            content
                .accessibilityLabel(Text(.storiesHomePartnerNoStory(people.partnerName)))
                .accessibilityIdentifier("stories.partner.empty")
        } else {
            Button {
                openPartnerStories(stories)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("stories.partner")
            .accessibilityValue(Text(ring == .unseen ? .storiesBadgeNew : .storiesBadgeSeen))
            .accessibilityLabel(Text(
                ring == .unseen
                    ? .storiesHomePartnerNewStory(people.partnerName)
                    : .storiesHomePartnerStory(people.partnerName)
            ))
        }
    }

    private func openPartnerStories(_ stories: [Story]) {
        openViewer(
            StoryViewerContent(stories: stories, startIndex: StoryTimeline.startIndex(in: stories), mode: .home),
            from: avatarFrames.partner
        )
    }

    private func ownNoteLabel(_ note: StoryNote?) -> LocalizedStringResource {
        if let note {
            .storiesNoteOwnAccessibility(note.text)
        } else {
            .storiesNoteAddAccessibility
        }
    }

    private func name(_ text: Text) -> some View {
        text
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .accessibilityHidden(true)
    }

    /// The composer slides in from the right by itself (`StoryComposerView`).
    private func openComposer() {
        guard let session = viewModel.beginComposer() else { return }
        withoutCoverSlide { composer = session }
    }

    private func openComposerAfterViewer() {
        guard composesAfterViewer else { return }
        composesAfterViewer = false
        openComposer()
    }
}
