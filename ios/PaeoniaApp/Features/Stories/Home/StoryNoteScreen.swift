import SwiftUI

/// A note, full screen. The person's avatar flies from its place on Home to the middle of
/// the screen with the bubble above it, and closing flies it back.
///
/// Editing your own note, the bubble is the text field and the row on the keyboard says
/// who sees it and shares it. The keyboard stays up until the note closes, which a tap on
/// empty space does too. A
/// failed save keeps the text here, and the error shows in the banner. Reading your
/// partner's note, the bubble shows all of it and the row says when it was shared.
///
/// Present and dismiss it with animations turned off and a clear background, so this
/// view runs the whole move itself: see `HomeStoriesStrip`.
struct StoryNoteScreen: View {
    enum Mode {
        /// Your note, which starts as the one on Home now, if any.
        case edit(current: StoryNote?)
        /// Your partner's note.
        case read(StoryNote)
    }

    let mode: Mode
    let viewModel: StoriesViewModel
    let people: StoryPeople
    /// Where the avatar sits on Home, ring included, in global coordinates.
    let sourceFrame: CGRect
    /// Removes the cover once the avatar is back on Home.
    let onClose: () -> Void

    @State private var draft: StoryNoteDraft
    @State private var isOpen = false
    @State private var isClosing = false
    /// Where the avatar rests when open, in global coordinates, measured from the layout.
    @State private var restingCenter: CGPoint?
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.avatarStyling) private var avatarStyling

    private static let avatarSize: CGFloat = 112
    /// The widest the text in the bubble gets before it wraps.
    private static let bubbleTextWidth: CGFloat = 200
    private static let bubbleDotSize: CGFloat = 14
    /// A bubble as wide as this has the dots under it with the shortest note.
    private static let bubbleMinWidth: CGFloat = 96
    private static let maxLines = 3

    init(
        mode: Mode,
        viewModel: StoriesViewModel,
        people: StoryPeople,
        sourceFrame: CGRect,
        onClose: @escaping () -> Void
    ) {
        self.mode = mode
        self.viewModel = viewModel
        self.people = people
        self.sourceFrame = sourceFrame
        self.onClose = onClose
        _draft = State(initialValue: StoryNoteDraft(text: Self.startText(mode)))
    }

    private static func startText(_ mode: Mode) -> String {
        switch mode {
        case let .edit(current): current?.text ?? ""
        case let .read(note): note.text
        }
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var current: StoryNote? {
        switch mode {
        case let .edit(current): current
        case let .read(note): note
        }
    }

    var body: some View {
        // The tap on empty space is a shortcut. VoiceOver closes through the close button.
        // swiftlint:disable:next accessibility_trait_for_button
        Group {
            if usesScrollLayout {
                scrollingNote
            } else {
                flyingNote
            }
        }
        .contentShape(.rect)
        .onTapGesture { if !viewModel.isSavingNote { close() } }
        .accessibilityAction(.escape) { if !viewModel.isSavingNote { close() } }
        .allowsHitTesting(!isClosing)
        .paeoniaBanner(bannerCenter)
        .preferredColorScheme(.dark)
    }

    private var flyingNote: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack {
                Color.paeoniaBackgroundSecondary
                avatarAndBubble
                    .scaleEffect(avatarScale)
                    .position(local(avatarCenter, from: origin))
            }
            // Fade the whole cover as the map takes over. Its coordinates can
            // change again during dismissal, carrying a still-visible copy of the portrait.
            .opacity(isOpen ? 1 : 0)
        }
        // The flying avatar ignores the keyboard. Where it rests comes from `controls`,
        // which makes room for the keyboard.
        .ignoresSafeArea()
        .overlay { controls }
    }

    // MARK: - Avatar and bubble

    private var sourceCenter: CGPoint {
        CGPoint(x: sourceFrame.midX, y: sourceFrame.midY)
    }

    private var avatarCenter: CGPoint {
        guard let restingCenter, isOpen || reduceMotion else { return sourceCenter }
        return restingCenter
    }

    /// The avatar is drawn at full size and scaled to its size on Home, so the photo, the
    /// initials and the bubble shrink together instead of being laid out again.
    private var avatarScale: CGFloat {
        guard !isOpen, !reduceMotion else { return 1 }
        return max(sourceFrame.width - StoryRingAvatar.ringGap * 2, 1) / Self.avatarSize
    }

    private func local(_ point: CGPoint, from origin: CGPoint) -> CGPoint {
        CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    /// The frame flies with the photo.
    private var avatar: some View {
        StoryFaceAvatar(
            story: StoryTimeline.onHome(
                viewModel.stories, author: isEditing ? people.currentUserID : people.partnerUserID, at: .now
            ).last?.displayMedia,
            mediaAssetID: isEditing ? people.currentPhotoAssetID : people.partnerPhotoAssetID,
            name: isEditing ? people.currentName : people.partnerName,
            tint: isEditing ? .paeoniaMe : .paeoniaPartner,
            size: Self.avatarSize,
            decoration: decoration
        )
        .accessibilityHidden(true)
    }

    private var decoration: AvatarDecoration {
        (isEditing ? avatarStyling?.decorations.own : avatarStyling?.decorations.partner) ?? .none
    }

    /// The bigger dot sits over the side of the head, and the smaller one leads down to it. A frame's
    /// horns or flowers stand there, so with a frame the dots lead down between them.
    private var dotsFromMiddle: CGFloat { decoration == .none ? 30 : 18 }

    /// The room a frame takes above and below the photo.
    private var frameOutset: CGFloat { decoration.noteClearance(photoSize: Self.avatarSize) }

    private var avatarAndBubble: some View {
        avatar
            .storyNoteBubble(clearance: frameOutset + PaeoniaSpacing.space12) {
                ThoughtBubble(dotSize: Self.bubbleDotSize, dotsFromMiddle: dotsFromMiddle) {
                    if isEditing {
                        bubbleField
                    } else {
                        WrappedWidth(maxWidth: Self.bubbleTextWidth) { noteText }
                            .modifier(BubbleTextStyle())
                            .frame(minWidth: Self.bubbleMinWidth)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                // Under the avatar: the button's top sits a little below the avatar's bottom.
                // The guide wraps the condition, because a guide inside an if is lost.
                removeButtonIfNeeded
                    .alignmentGuide(.bottom) { [frameOutset] in $0[.top] - frameOutset - PaeoniaSpacing.space8 }
            }
    }

    private var noteText: some View {
        Text(verbatim: draft.text)
            .foregroundStyle(.paeoniaTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(.storiesNotePartnerAccessibility(people.partnerName, draft.text)))
    }

    /// Keep the start of the line still as the prompt gives way to the first
    /// letter. The regular layout grows upward, the scrolling one downward.
    private var bubbleField: some View {
        // A tap on the padding focuses the field, which VoiceOver already does.
        // swiftlint:disable:next accessibility_trait_for_button
        noteField
            // A taller field extends under the keyboard at the largest sizes.
            // Let the text view follow the insertion point after the third line.
            .lineLimit(1...Self.maxLines)
            .frame(width: usesScrollLayout ? nil : Self.bubbleTextWidth)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(BubbleTextStyle())
            .contentShape(.rect)
            .onTapGesture { isFocused = true }
    }

    private var noteField: some View {
        PaeoniaMultilineTextField(
            text: $draft.text,
            label: .storiesNoteFieldPrompt,
            prompt: Text(dynamicTypeSize.isAccessibilitySize ? .storiesNotePlaceholder : .storiesNoteFieldPrompt)
                .foregroundStyle(.paeoniaTextSecondary)
        )
        .focused($isFocused)
        .foregroundStyle(.paeoniaTextPrimary)
        .onChange(of: draft.text) { _, newText in
            let capped = StoryNote.capped(newText)
            if capped != newText { draft.text = capped }
        }
    }

    private struct BubbleTextStyle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(PaeoniaTypography.bodyEmphasis)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, PaeoniaSpacing.space20)
                .padding(.vertical, PaeoniaSpacing.space12)
        }
    }

    @ViewBuilder
    private var removeButtonIfNeeded: some View {
        if isEditing, current != nil {
            StoryNoteRemoveButton { Task { await save("") } }
                .disabled(viewModel.isSavingNote)
        }
    }
}

// MARK: - Controls

private extension StoryNoteScreen {
    var controls: some View {
        VStack(spacing: 0) {
            HStack {
                closeButton
                Spacer()
                // The partner's avatar keeps its place in the corner.
                Color.clear
                    .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                    .partnerOverlayRegion(.toolbarAvatar)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            restingPlace
            Spacer(minLength: 0)
            HStack(spacing: PaeoniaSpacing.space12) {
                caption
                Spacer(minLength: 0)
                shareButton
            }
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .padding(.bottom, PaeoniaSpacing.space8)
            .paeoniaBannerBottomEdge()
        }
        .contentMargins(for: .container, edges: .horizontal)
        .opacity(isOpen ? 1 : 0)
    }

    var closeButton: some View {
        StoryNoteCloseButton { close() }
            .disabled(viewModel.isSavingNote)
    }

    @ViewBuilder
    var shareButton: some View {
        if isEditing {
            StoryNoteShareButton(isEnabled: draft.canShare, isSaving: viewModel.isSavingNote) {
                Task { await save(draft.text) }
            }
        }
    }

    var caption: some View {
        bottomLabel
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    var bottomLabel: some View {
        if isEditing {
            Label {
                Text(.storiesNoteAudience(people.partnerName))
            } icon: {
                Image(systemName: "heart.fill").accessibilityHidden(true)
            }
        } else if let current {
            Label {
                Text(current.createdAt, format: Date.RelativeFormatStyle(
                    presentation: .named, capitalizationContext: .beginningOfSentence
                ))
            } icon: {
                Image(systemName: "clock").accessibilityHidden(true)
            }
        }
    }

    /// An empty copy of the open layout: a note of two lines, the avatar, and the button under it.
    /// It centers them between the close button and the bottom row, and the flying avatar rests
    /// where its avatar is. A shorter or taller note is a line off the middle, so the avatar
    /// stays still while the person writes.
    var restingPlace: some View {
        VStack(spacing: 0) {
            // An empty string reserves only one line, so this holds a space.
            Text(verbatim: " ")
                .lineLimit(2, reservesSpace: true)
                .modifier(BubbleTextStyle())
            Color.clear
                .frame(width: Self.avatarSize, height: Self.avatarSize)
                .onGeometryChange(for: CGPoint.self) { proxy in
                    let frame = proxy.frame(in: .global)
                    return CGPoint(x: frame.midX, y: frame.midY)
                } action: { center in
                    // The first measure starts the flight. A keyboard opening moves it along.
                    guard !isClosing else { return }
                    if restingCenter == nil {
                        restingCenter = center
                        open()
                    } else {
                        withAnimation(reduceMotion ? nil : motion) { restingCenter = center }
                    }
                }
                .padding(.top, PaeoniaSpacing.space12)
                .padding(.vertical, frameOutset)
            removeButtonIfNeeded
                .padding(.top, PaeoniaSpacing.space8)
        }
        .hidden()
        .accessibilityHidden(true)
    }

    /// An overlay above the portrait has no room to scroll. At larger sizes and
    /// compact heights, put the text and portrait in the same scroll view instead.
    var usesScrollLayout: Bool {
        dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
            || (!isEditing && draft.text.contains(where: \.isNewline))
    }

    var scrollingNote: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space12) {
                closeButton
                Spacer(minLength: 0)
                shareButton
            }
            ScrollView {
                VStack(spacing: isEditing ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) {
                    scrollingBubble
                    avatar.padding(.vertical, frameOutset)
                    removeButtonIfNeeded
                    caption
                }
                // At large sizes a single wrapped line can move the portrait
                // by half its height. Keep the keyboard and toolbar independent.
                .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: draft.text)
                .padding(.top, isEditing ? 0 : PaeoniaSpacing.space16)
                .padding(.bottom, PaeoniaSpacing.space16)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.never)
            // Keep the field at the top as the keyboard appears and leaves.
            // A note being read can use the center of the available space.
            .defaultScrollAnchor(isEditing ? .top : .center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .background(Color.paeoniaBackgroundSecondary.ignoresSafeArea())
        .opacity(isOpen ? 1 : 0)
        .onAppear(perform: open)
    }

    var scrollingBubble: some View {
        ThoughtBubble(dotSize: Self.bubbleDotSize, dotsFromMiddle: dotsFromMiddle) {
            if isEditing {
                bubbleField
            } else {
                noteText.modifier(BubbleTextStyle()).frame(minWidth: Self.bubbleMinWidth)
            }
        }
    }

    // MARK: - Actions

    var motion: Animation {
        reduceMotion || usesScrollLayout ? PaeoniaMotion.stateChange : PaeoniaMotion.heroMorph
    }

    func open() {
        guard !isOpen, !isClosing else { return }
        guard isEditing else { return withAnimation(motion) { isOpen = true } }
        // The first keyboard after a launch holds the app while it loads, and a flight already on its
        // way then starts over from Home. So the keyboard goes first, and the flight a frame later.
        isFocused = true
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            guard !isClosing else { return }
            withAnimation(motion) { isOpen = true }
        }
    }

    func close() {
        guard !isClosing else { return }
        isClosing = true
        isFocused = false
        withAnimation(motion) { isOpen = false } completion: { onClose() }
    }

    func save(_ note: String) async {
        let shouldClose = await draft.save(using: viewModel, submitting: note)
        if shouldClose {
            close()
        }
    }
}
