import SwiftUI

/// The editor's controls while nothing else goes on: discard at the top left, the rail at the
/// top right, and Save and Share at the bottom.
struct StoryEditorIdleControls: View {
    let editor: StoryEditorModel
    let destination: any StoryComposerDestination
    let partnerName: String
    let explainer: LocalizedStringResource?
    let isInCameraTab: Bool
    /// The person moves words, crops with a pinch or pulls the picture.
    let isCanvasBusy: Bool
    @Binding var isShowingDescription: Bool
    let startText: () -> Void
    let discard: () -> Void
    let onPosted: () -> Void
    @State private var hasAppeared = false

    @Environment(\.partnerOverlayTabIsActive) private var isFrontTab
    @AccessibilityPresentation(.media) private var showsMediaDescriptions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            StoryTopRow(isHeld: isCanvasBusy) {
                StoryEditorButton(
                    systemImage: "xmark",
                    label: editor.isVideo ? .storiesEditorDiscardVideo : .storiesEditorDiscardPhoto,
                    action: discard
                )
                .accessibilityIdentifier("story.composer.discardMedia")
            } trailing: {
                rail
            }
            Spacer(minLength: 0)
            Group {
                explanation
                actions.layoutPriority(1).paeoniaBannerBottomEdge(isActive: isFrontTab)
            }
            // On an iPad the row stays short, in the middle where the shutter was.
            .frame(maxWidth: isInCameraTab ? 480 : .infinity)
            .padding(.horizontal, isInCameraTab ? PaeoniaSpacing.space12 : PaeoniaSpacing.space16)
            // The tab bar still shows here in the editor's first frame.
            .opacity(isInCameraTab && !hasAppeared ? 0 : 1)
        }
        .onAppear { withAnimation(.linear(duration: 0.12)) { hasAppeared = true } }
        .padding(.bottom, PaeoniaSpacing.space8)
        .disabled(editor.work != .idle || destination.isPosting)
    }

    @ViewBuilder
    private var actions: some View {
        if let camera = destination as? ThreadChatViewOnceDestination, dynamicTypeSize.isAccessibilitySize {
            ThreadChatDeliveryPicker(camera: camera)
        }
        HStack(spacing: PaeoniaSpacing.space8) {
            StoryEditorButton(
                systemImage: "square.and.arrow.down", label: .storiesEditorSave, isWorking: editor.work == .saving
            ) { Task { await editor.save() } }
            .accessibilityIdentifier("story.editor.save")
            if let camera = destination as? CameraSendDestination {
                StoryEditorButton(
                    systemImage: editor.isInMemories ? "checkmark" : MainTab.memories.systemImage,
                    label: editor.isInMemories ? .cameraSendMemoriesSaved : .cameraSaveToMemories,
                    isWorking: editor.work == .remembering
                ) { Task { await editor.remember(with: camera) } }
                .accessibilityIdentifier("camera.saveToMemories")
            }
            if let camera = destination as? ThreadChatViewOnceDestination, !dynamicTypeSize.isAccessibilitySize {
                ThreadChatDeliveryPicker(camera: camera)
                    .layoutPriority(1)
            }
            if !isInCameraTab { Spacer(minLength: 0) }
            shareButton
        }
    }

    @ViewBuilder
    private var explanation: some View {
        if let explainer, (destination as? ThreadChatViewOnceDestination)?.mode != .keep {
            let note = Text(explainer)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                note
                ScrollView { note.frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.vertical, PaeoniaSpacing.space8)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .background(.black.opacity(0.62), in: .rect(cornerRadius: PaeoniaRadius.chip))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var rail: some View {
        let layout = verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
        return layout {
            StoryEditorButton(systemImage: "textformat", label: .storiesEditorAddText, action: startText)
                .accessibilityIdentifier("story.editor.text")
            StoryEditorButton(systemImage: "scribble", label: .storiesEditorDraw) {
                StoryEditorView.animate(reduceMotion) { editor.startDrawing() }
            }
            .accessibilityIdentifier("story.editor.draw")
            StoryEditorButton(systemImage: "crop", label: .storiesEditorCrop) {
                StoryEditorView.animate(reduceMotion) { editor.startCropping() }
            }
            .accessibilityIdentifier("story.editor.crop")
            if editor.isVideo {
                StoryEditorButton(
                    systemImage: editor.edits.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    label: .storiesEditorSound,
                    tint: editor.edits.isMuted ? Color.paeoniaAccentPrimary.paeoniaShade(.strong) : nil
                ) {
                    editor.toggleSound()
                    PaeoniaHaptics.selection()
                }
                .accessibilityAddTraits(editor.edits.isMuted ? .isToggle : [.isToggle, .isSelected])
                .accessibilityIdentifier("story.editor.sound")
            }
            // Where the composer showed its description field: for VoiceOver, with the setting
            // that always shows descriptions, or for a description too long to share.
            if showsMediaDescriptions || PhotoDescription.isTooLong(editor.accessibilityText) {
                StoryEditorButton(systemImage: "text.below.photo", label: .storiesEditorDescription) {
                    isShowingDescription = true
                }
                .accessibilityIdentifier("story.editor.description")
            }
        }
    }

    private func shareLabel(_ text: some View) -> some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            text
            sharePlane
        }
    }

    private var sharePlane: some View {
        Image(systemName: "paperplane.fill")
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityHidden(true)
    }

    private var shareButton: some View {
        let isSharing = editor.work == .sharing || destination.isPosting
        return Button {
            if let camera = destination as? CameraSendDestination {
                // Each time it opens, nothing is ticked, unless a link closed it before the person was done.
                camera.choice = editor.interruptedChoice?.listed(in: camera.questions)
                    ?? CameraSendChoice(memoryTitle: CameraSendChoice.dayTitle(.now))
                editor.interruptedChoice = nil
                camera.onPickPlaces(editor)
                return
            }
            Task {
                if await editor.share(to: destination) { onPosted() }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                shareLabel(Text(destination.shareLabel(partnerName: partnerName)).fixedSize())
                let compact = Text(destination.compactShareLabel)
                if isInCameraTab {
                    shareLabel(compact.lineLimit(1).minimumScaleFactor(0.5))
                } else {
                    shareLabel(compact.fixedSize())
                    if dynamicTypeSize.isAccessibilitySize {
                        shareLabel(compact.fixedSize(horizontal: false, vertical: true))
                    } else {
                        // Beside the chat's picker on a small screen there is no room for the word.
                        sharePlane
                    }
                }
            }
            .font(PaeoniaTypography.button)
            .foregroundStyle(.paeoniaTextInverse)
            .frame(maxWidth: isInCameraTab ? .infinity : nil, minHeight: PaeoniaSpacing.compactButtonHeight)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isSharing, spinnerColor: .paeoniaTextInverse))
        }
        .buttonStyle(.glassProminent)
        .tint(.paeoniaAccentPrimary)
        .disabled(PhotoDescription.isTooLong(editor.accessibilityText))
        .accessibilityLabel(Text(destination.shareLabel(partnerName: partnerName)))
        .accessibilityHint(destination.shareHint(partnerName: partnerName).map { Text($0) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("story.composer.share")
    }
}

/// Typing words: the color row and a slider just above the keyboard, and the words in the middle
/// of the space above them. A switch by the slider picks what the two change: the words' color
/// and size, or their box's color and how solid it is. Everything else dims. Return, or a tap
/// anywhere outside the field, ends editing. Losing the keyboard does not, because the color
/// picker takes it while it shows.
///
/// It makes room for the keyboard itself instead of through the safe area, and only while words
/// are typed. As editing ends the keyboard goes down, and the controls and the words fade where
/// they are instead of following it.
struct StoryTextEditingControls: View {
    let editor: StoryEditorModel
    let textSpace: Namespace.ID
    let focusedTextID: FocusState<UUID?>.Binding
    let endEditing: () -> Void

    /// How far the keyboard reaches into the controls' space.
    @State private var keyboardInset: CGFloat = 0
    /// The controls' space on the screen, inside the safe area but under the keyboard.
    @State private var space = CGRect.zero

    var body: some View {
        ZStack {
            // The dim behind is the editor's (`StoryEditorView`), so it fades out after this goes.
            Color.clear
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: endEditing)
                // The way out for VoiceOver and Switch Control, after everything else.
                .accessibilityElement()
                .accessibilityLabel(Text(.commonDone))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { endEditing() }
                .accessibilitySortPriority(-1)
                .accessibilityIdentifier("story.editor.textDone")
            StoryTopRow(isHeld: false) { StoryTopRowGap() } trailing: { EmptyView() }
                .frame(maxHeight: .infinity, alignment: .top)
            editing
        }
        // In the pass that moves the keyboard, so the controls move with it.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
            keyboardDidMove($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
            keyboardDidMove($0)
        }
        .accessibilityAction(.escape, endEditing)
    }

    /// The words in the space above the keyboard, and the controls just above it.
    private var editing: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if let item = editor.editedText {
                Spacer(minLength: PaeoniaSpacing.space12)
                // Outside the side margins, so it wraps where the words do (`StoryTextLines`).
                field(item)
                    .frame(maxWidth: .infinity)
                    .ignoresSafeArea(.container, edges: editor.hasRoomBesidePicture ? .horizontal : [])
                Spacer(minLength: PaeoniaSpacing.space12)
            }
            Group {
                if let item = editor.editedText {
                    HStack(spacing: PaeoniaSpacing.space8) {
                        StoryTextPartPicker(editor: editor, style: item.style)
                        slider(item)
                    }
                    // Their symbols have to fit in the row.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                WidgetDrawingColorControlsView(viewModel: editor, isGlass: true)
            }
            .padding(.horizontal, PaeoniaSpacing.space16)
            // The words give way first when the space is short.
            .layoutPriority(1)
        }
        .padding(.top, PaeoniaSpacing.space8)
        .padding(.bottom, PaeoniaSpacing.space8 + keyboardInset)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
        // Inside the space that reaches under the keyboard. Outside, the frame stops at the
        // keyboard once SwiftUI makes room for it, and the keyboard seems to reach nothing.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { space = $0 }
        .ignoresSafeArea(.keyboard)
    }

    private func keyboardDidMove(_ notification: Notification) {
        // Once editing ends, the controls stay where they are while they fade.
        guard editor.editedText != nil else { return }
        let isHiding = notification.name == UIResponder.keyboardWillHideNotification
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, !isHiding
        else {
            keyboardInset = 0
            return
        }
        // The composer covers the screen, so its points are the screen's.
        keyboardInset = max(0, space.maxY - frame.minY)
    }

    @ViewBuilder
    private func slider(_ item: StoryTextItem) -> some View {
        if editor.textPart == .background, let fill = item.style.fill {
            StoryEditorSlider(
                value: fill.opacity, range: StoryTextFill.opacities, label: .storiesEditorBackgroundOpacity,
                smallSymbol: "square.dashed", largeSymbol: "square.fill"
            ) { editor.setBackgroundOpacity($0) }
            .accessibilityIdentifier("story.editor.backgroundOpacity")
        } else {
            StoryEditorSlider(
                value: item.size, range: StoryTextItem.sizes, label: .storiesEditorTextSize,
                smallSymbol: "textformat.size.smaller", largeSymbol: "textformat.size.larger"
            ) { editor.setTextSize($0) }
            .accessibilityIdentifier("story.editor.textSize")
        }
    }

    /// The label shows the words and their box, and the field over it shows only the cursor and
    /// the selection. Both break the lines in the same places (`StoryTextLines`).
    private func field(_ item: StoryTextItem) -> some View {
        let frameWidth = editor.edits.frameSize.width
        return PaeoniaMultilineTextField(
            // Its own item, by id: while it fades out nothing is being edited any more.
            text: Binding(get: { editor.text(of: item.id) }, set: { editor.setText($0, for: item.id) }),
            label: .storiesEditorTextField,
            // Return ends editing instead of starting a line. Lines break where the words wrap.
            onReturn: endEditing
        )
        .submitLabel(.done)
        .storyTextFont(item, frameWidth: frameWidth)
        .foregroundStyle(.clear)
        .frame(maxWidth: StoryTextLines.width(item, frameWidth: frameWidth))
        .tint(.white)
        .focused(focusedTextID, equals: item.id)
        .onAppear { focusedTextID.wrappedValue = item.id }
        .accessibilityIdentifier("story.editor.textField")
        // Behind the field, so a box wider than the field does not widen the controls.
        .background {
            StoryTextLabel(item: item, frameWidth: frameWidth)
                .accessibilityHidden(true)
        }
        .matchedGeometryEffect(id: item.id, in: textSpace, properties: .position)
        .transition(.opacity)
    }
}

/// Picks what the color row and the slider change while words are typed: the words, or their
/// background. The background button opens into the three styles, and the words button or no
/// background closes it again, so the slider keeps its room while the words change.
private struct StoryTextPartPicker: View {
    let editor: StoryEditorModel
    let style: StoryTextStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            part("textformat", label: .storiesEditorWords, isSelected: editor.textPart == .words) {
                animate { editor.editWords() }
            }
            .accessibilityAddTraits(editor.textPart == .words ? .isSelected : [])
            .accessibilityIdentifier("story.editor.words")
            if editor.textPart == .background {
                ForEach(StoryTextStyle.Kind.allCases, id: \.self) { kind in
                    part(Self.symbol(kind), label: Self.name(kind), isSelected: style.kind == kind) {
                        animate { editor.setTextStyle(kind) }
                    }
                    .accessibilityAddTraits(style.kind == kind ? .isSelected : [])
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            } else {
                part(Self.symbol(style.kind), label: .storiesEditorTextStyle, isSelected: false) {
                    animate { editor.editBackground() }
                }
                .accessibilityValue(Text(Self.name(style.kind)))
                .accessibilityHint(Text(style == .plain ? .storiesEditorBandAddHint : .storiesEditorTextStyleHint))
                .accessibilityIdentifier("story.editor.textStyle")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .paeoniaGlassEffect(.regular, in: Capsule())
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange, change)
    }

    private static func symbol(_ kind: StoryTextStyle.Kind) -> String {
        switch kind {
        case .plain: "square.slash"
        case .band: "rectangle.fill"
        case .box: "a.square.fill"
        }
    }

    private static func name(_ kind: StoryTextStyle.Kind) -> LocalizedStringResource {
        switch kind {
        case .plain: .storiesEditorTextStylePlain
        case .band: .storiesEditorTextStyleBand
        case .box: .storiesEditorTextStyleBox
        }
    }

    /// Selected is the part the color row and the slider change.
    private func part(
        _ systemImage: String, label: LocalizedStringResource, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
                .font(.body.weight(.semibold))
                .foregroundStyle(isSelected ? .black : .white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .background(Circle().fill(isSelected ? .white : .clear))
                // A 44 point target around the 36 point circle.
                .padding(PaeoniaSpacing.space4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(label))
    }
}

/// Drawing: Done at the top, and at the bottom the widget's tools, colors and size, so the
/// canvas over the frame keeps the middle of the screen. The paint bucket stays out: on a
/// story it would cover the photo. The button at the top left hides everything but itself,
/// and the rest fades while a line is drawn, so strokes can go anywhere.
struct StoryDrawingControls: View {
    let editor: StoryEditorModel

    private static let tools = WidgetDrawingTool.allCases.filter { !$0.isFill }

    @Environment(\.partnerOverlayTabIsActive) private var isFrontTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDrawing = editor.pen.isStrokeInProgress
        VStack(spacing: PaeoniaSpacing.space8) {
            StoryTopRow(isTrailingBeside: true, isHeld: isDrawing) {
                toolsToggle
            } trailing: {
                Button {
                    StoryEditorView.animate(reduceMotion) { editor.finishDrawing() }
                } label: {
                    Text(.commonDone).font(PaeoniaTypography.button)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .accessibilityIdentifier("story.editor.drawDone")
                // Taller than the round buttons in the row, so center it on them.
                .frame(height: PaeoniaSpacing.compactButtonHeight)
                // Hidden, it keeps its room, so the partner's avatar stays put.
                .opacity(isDrawing || editor.hidesDrawingTools ? 0 : 1)
            }
            Spacer()
            if !editor.hidesDrawingTools {
                VStack(spacing: PaeoniaSpacing.space8) {
                    WidgetDrawingToolControlsView(viewModel: editor.pen, tools: Self.tools, isGlass: true)
                    WidgetDrawingColorControlsView(viewModel: editor, isGlass: true)
                    WidgetDrawingSizeControlsView(viewModel: editor.pen)
                        .paeoniaGlassEffect(.regular, in: Capsule(style: .continuous))
                }
                .paeoniaBannerBottomEdge(isActive: isFrontTab)
                .padding(.horizontal, PaeoniaSpacing.space16)
                .opacity(isDrawing ? 0 : 1)
                .transition(.opacity)
            }
        }
        // Faded tools take no taps.
        .allowsHitTesting(!isDrawing)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isDrawing)
        .padding(.bottom, PaeoniaSpacing.space8)
    }

    private var toolsToggle: some View {
        StoryEditorButton(
            // The eye shows whether the tools are showing, and the label says what a tap does.
            systemImage: editor.hidesDrawingTools ? "eye.slash" : "eye",
            label: editor.hidesDrawingTools ? .storiesEditorShowTools : .storiesEditorHideTools
        ) {
            StoryEditorView.animate(reduceMotion) { editor.hidesDrawingTools.toggle() }
        }
        .accessibilityIdentifier("story.editor.drawingTools")
    }
}
