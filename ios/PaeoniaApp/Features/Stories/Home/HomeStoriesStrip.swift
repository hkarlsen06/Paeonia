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
    /// Places the two avatars itself, as the map does on Home. Nil lays them out in a row.
    /// Placed avatars leave out the names.
    var arrange: ((_ own: AnyView, _ partner: AnyView) -> AnyView)?
    /// In the row, a view between the two avatars, centered on them, such as the heart.
    /// It overlaps each avatar by `middleOverlap`.
    var middle: AnyView?
    var middleOverlap: CGFloat = 0
    var onMarkerMeasurements: (StoryMarkerMeasurements) -> Void = { _ in }

    @State private var viewer: StoryViewerContent?
    @State private var isComposing = false
    /// A story went from the composer, so its wave plays once the sheet has closed.
    @State private var hasPostedStory = false
    @State private var openNote: OpenNote?
    /// Both avatars on screen, so the note screen can fly them from here.
    @State private var ownAvatarFrame: CGRect = .zero
    @State private var partnerAvatarFrame: CGRect = .zero
    /// The viewer's Add button closes it first, then the composer opens.
    @State private var composesAfterViewer = false
    @State private var isStyling = false
    @State private var ownSize: CGSize = .zero
    @State private var partnerSize: CGSize = .zero
    @State private var ownNoteHeight: CGFloat = 0
    @State private var partnerNoteHeight: CGFloat = 0
    /// The partner's weather and battery bubbles, which hang half below the portrait.
    @State private var partnerStatusHeight: CGFloat = 0
    @AccessibilityPresentation(.controls) private var showsControls
    @Environment(\.avatarStyling) private var avatarStyling
    @Environment(\.screenWave) private var screenWave

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// A marker's width in the row at accessibility sizes, so its name and the add button fit
    /// on one line. 66 points at the default size is about 220 at the largest.
    @ScaledMetric(relativeTo: .caption) private var accessibleRowMarkerWidth: CGFloat = 66

    /// Center to center, wide enough that the two bubbles never touch, and narrow enough
    /// that the partner's bubble stays clear of the streak in the corner.
    private var avatarSpacing: CGFloat { StoryNoteBubble.maxWidth - avatarSize + PaeoniaSpacing.space8 }

    var body: some View {
        // Stories leave Home a day after they were posted, so the rings follow the clock.
        TimelineView(.everyMinute) { context in
            row(now: context.date)
        }
        .onChange(of: markerMeasurements) { _, measurements in
            onMarkerMeasurements(measurements)
        }
        .fullScreenCover(item: $viewer, onDismiss: openComposerAfterViewer) { content in
            StoryViewer(
                content: content,
                people: people,
                viewModel: viewModel,
                onAddStory: {
                    composesAfterViewer = true
                    viewer = nil
                }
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
            isComposing = true
        }
        .sheet(isPresented: $isComposing, onDismiss: playPostedWave) {
            StoryComposerView(viewModel: viewModel, partnerName: people.partnerName) {
                hasPostedStory = true
            }
            .analyticsScreen("story_composer")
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
                withoutAnimation { openNote = nil }
            }
            .analyticsScreen("story_note")
            .presentationBackground(.clear)
        }
        // Keeps what the partner's status badge says, whose sheet covers Home too.
        .transformPreference(HomeIsCoveredKey.self) { covered in
            covered = covered || viewer != nil || isComposing || openNote != nil || isStyling
        }
        .preference(key: HomeNoteIsOpenKey.self, value: openNote != nil)
    }

    /// Opens the story a push named. A story that left Home opens alone in the archive style.
    /// A story that is gone ends the request without opening anything.
    private func openRequestedStory(_ request: StoryOpenRequest?) {
        guard let request else { return }
        defer { viewModel.consumeOpenRequest() }
        guard let story = viewModel.stories.first(where: { $0.id == request.storyID }) else { return }
        let onHome = StoryTimeline.onHome(viewModel.stories, author: story.authorUserID, at: Date())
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

    /// A wave from a sheet would play under it, so the story's wave waits for the composer to
    /// close and rings out from your avatar, which now shows the new story.
    private func playPostedWave() {
        guard hasPostedStory else { return }
        hasPostedStory = false
        if !screenWave(from: ownAvatarFrame, style: .storyPosted) {
            PaeoniaHaptics.storyShared()
        }
    }

    private func showNote(_ mode: StoryNoteScreen.Mode, from sourceFrame: CGRect) {
        let open = OpenNote(mode: mode, sourceFrame: sourceFrame)
        withoutAnimation { openNote = open }
    }

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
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
                let diameter = avatarSize + 2 * StoryRingAvatar.ringGap
                let alignment = Alignment(horizontal: .center, vertical: .storyAvatarMiddle)
                arrange(
                    AnyView(ownView.frame(height: diameter, alignment: alignment)),
                    AnyView(partnerView.frame(height: diameter, alignment: alignment))
                )
            } else if dynamicTypeSize.isAccessibilitySize {
                // Side by side while the wider markers fit, as on a wide iPad, and one
                // above the other on a phone.
                ViewThatFits(in: .horizontal) {
                    sideBySide(ownView, partnerView)
                    VStack(spacing: PaeoniaSpacing.space24) {
                        ownView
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

    private func sideBySide(_ own: some View, _ partner: some View) -> some View {
        HStack(alignment: .storyAvatarMiddle, spacing: middle == nil ? avatarSpacing : -middleOverlap) {
            own
            if let middle {
                middle
            }
            partner
        }
    }

    private var markerMeasurements: StoryMarkerMeasurements {
        let diameter = avatarSize + 2 * StoryRingAvatar.ringGap
        var measurements = StoryMarkerMeasurements(size: ownSize, noteHeight: ownNoteHeight, portraitDiameter: diameter)
        measurements.include(StoryMarkerMeasurements(
            size: partnerSize, noteHeight: partnerNoteHeight, portraitDiameter: diameter
        ))
        return measurements
    }
}

extension HomeStoriesStrip {
    private func ownAvatar(_ stories: [Story], note: StoryNote?) -> some View {
        let decoration = avatarStyling?.decorations.own ?? .none
        return VStack(spacing: 0) {
            noteSpace(note?.text, decoration: decoration)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ownNoteHeight = $0 }
            ownAvatarButton(stories)
                .alignmentGuide(.storyAvatarMiddle) { $0[VerticalAlignment.center] }
                .storyNoteBubble(clearance: noteClearance(decoration)) {
                    Button {
                        showNote(.edit(current: note), from: ownAvatarFrame)
                    } label: {
                        StoryNoteBubble(text: note?.text)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(ownNoteLabel(note)))
                }
            addButton
                .padding(.top, pillClearance(decoration))
            if arrange == nil, showsControls {
                name(Text(.storiesHomeYourStory))
                    .padding(.top, PaeoniaSpacing.space8)
            }
        }
        .frame(width: markerWidth(decoration))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { ownSize = $0 }
    }

    private func markerWidth(_ decoration: AvatarDecoration) -> CGFloat {
        let width = max(
            StoryNoteBubble.maxWidth, avatarSize + 2 * max(StoryRingAvatar.ringGap, avatarSize * decoration.outset)
        )
        guard dynamicTypeSize.isAccessibilitySize else { return width }
        let accessibleWidth = max(width, avatarSize + 2 * PaeoniaSpacing.space32)
        // The map places the markers itself and leaves out the names, so only the row widens.
        return arrange == nil ? max(accessibleWidth, accessibleRowMarkerWidth) : accessibleWidth
    }

    /// Room above the partner's story pill: a row below the weather and battery bubbles while both show,
    /// with the same gap between the two rows as between the portrait and the first.
    private func storyPillClearance(hasStory: Bool, decoration: AvatarDecoration) -> CGFloat {
        guard hasStory, partnerStatusHeight > 0 else { return pillClearance(decoration) }
        return pillClearance(decoration) + partnerStatusHeight + Self.avatarGap
    }

    /// The gap between a portrait, its decoration included, and the note bubble above it or the pills
    /// below it, and between two rows of pills.
    private static let avatarGap = PaeoniaSpacing.space8

    /// How far what shows of the portrait reaches past its frame. A plain portrait shows its dark
    /// backing and ring out to the frame. A decorated one has neither, so it shows the photo, which sits
    /// `ringGap` inside the frame, and the artwork, which can reach past it.
    private func reach(_ decoration: AvatarDecoration, outset: CGFloat) -> CGFloat {
        decoration == .none ? 0 : avatarSize * outset - StoryRingAvatar.ringGap
    }

    /// From the bottom of the portrait's frame to the top of its first pill.
    private func pillClearance(_ decoration: AvatarDecoration) -> CGFloat {
        reach(decoration, outset: decoration.bottomOutset) + Self.avatarGap
    }

    /// From the top of the portrait's frame to the bottom of its note bubble's body.
    private func noteClearance(_ decoration: AvatarDecoration) -> CGFloat {
        reach(decoration, outset: decoration.topOutset) + Self.avatarGap
    }

    private func noteSpace(_ text: String?, decoration: AvatarDecoration) -> some View {
        StoryNoteBubble.bodySpace(text: text)
            .padding(.bottom, noteClearance(decoration))
    }

    /// Opens your stories, or the composer when you have none.
    private func ownAvatarButton(_ stories: [Story]) -> some View {
        Button {
            if stories.isEmpty {
                isComposing = true
            } else {
                viewer = StoryViewerContent(stories: stories, startIndex: 0, mode: .home)
            }
        } label: {
            StoryRingAvatar(
                mediaAssetID: people.currentPhotoAssetID,
                name: people.currentName,
                tint: .paeoniaPartnerOne,
                ring: stories.isEmpty ? .noStory : .seen,
                size: avatarSize,
                decoration: avatarStyling?.decorations.own ?? .none
            )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ownAvatarFrame = $0 }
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
            isComposing = true
        } label: {
            Label { Text(.storiesHomeAddButton) } icon: { Image(systemName: "plus") }
                .modifier(StoryBadgeStyle())
                .frame(
                    minWidth: PaeoniaSpacing.compactButtonHeight,
                    minHeight: PaeoniaSpacing.compactButtonHeight,
                    alignment: .top
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                .overlay(alignment: .top) { partnerStatusBadge(decoration: decoration) }
                .storyNoteBubble(clearance: noteClearance(decoration)) {
                    if let note {
                        Button {
                            showNote(.read(note), from: partnerAvatarFrame)
                        } label: {
                            StoryNoteBubble(text: note.text)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(.storiesNotePartnerAccessibility(people.partnerName, note.text)))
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

    /// The partner's weather and battery in the slot under their portrait, level with the add-story
    /// pill, and centred so it stays on screen when the portrait sits near the edge. A story pill moves
    /// one row down (`storyPillClearance`). It sits over the story button, not in it, so a tap on it
    /// opens the partner's status and not their story.
    private func partnerStatusBadge(decoration: AvatarDecoration) -> some View {
        let diameter = avatarSize + 2 * StoryRingAvatar.ringGap
        let drop = partnerStatusHeight / 2 + pillClearance(decoration)
        return Color.clear
            .frame(width: diameter, height: diameter)
            .overlay(alignment: .bottom) {
                PartnerStatusBadge(partnerName: people.partnerName) { partnerStatusHeight = $0 }
                    .alignmentGuide(VerticalAlignment.bottom) { badge in
                        badge[VerticalAlignment.center] - drop
                    }
            }
    }

    /// The partner's portrait and action row form one story button.
    @ViewBuilder
    private func partnerAvatarButton(
        _ stories: [Story], ring: StoryRingState, decoration: AvatarDecoration
    ) -> some View {
        let content = VStack(spacing: 0) {
            StoryRingAvatar(
                mediaAssetID: people.partnerPhotoAssetID,
                name: people.partnerName,
                tint: .paeoniaPartnerTwo,
                ring: ring,
                size: avatarSize,
                decoration: decoration
            )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { partnerAvatarFrame = $0 }
            .alignmentGuide(.storyAvatarMiddle) { $0[VerticalAlignment.center] }
            StoryStatusBadge(ring: ring == .noStory ? .seen : ring)
                .opacity(ring == .noStory ? 0 : 1)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight, alignment: .top)
                .padding(.top, storyPillClearance(hasStory: ring != .noStory, decoration: decoration))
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
        viewer = StoryViewerContent(stories: stories, startIndex: StoryTimeline.startIndex(in: stories), mode: .home)
    }

    private func ownNoteLabel(_ note: StoryNote?) -> LocalizedStringResource {
        if let note {
            .storiesNoteOwnAccessibility(note.text)
        } else {
            .storiesNoteAddAccessibility
        }
    }

    /// One line, shrinking for a long name, so a name never breaks in the middle of a word.
    private func name(_ text: Text) -> some View {
        text
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityHidden(true)
    }

    private func openComposerAfterViewer() {
        guard composesAfterViewer else { return }
        composesAfterViewer = false
        isComposing = true
    }
}

extension VerticalAlignment {
    private enum StoryAvatarMiddle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// The middle of the avatars in the stories row, below the room kept for note bubbles.
    static let storyAvatarMiddle = VerticalAlignment(StoryAvatarMiddle.self)
}
