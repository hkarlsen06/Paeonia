import SwiftUI

/// "Send to": where the photo or video from the camera in the tab bar goes. Several places can be
/// ticked, and nothing is ticked when it opens.
struct CameraSendSheet: View {
    @Bindable var camera: CameraSendDestination
    /// The photo or video is in Memories already, saved with the button in the editor.
    let isInMemories: Bool
    /// Sends the photo or video and closes the sheet. False when it couldn't be sent.
    let onSend: () async -> Bool

    /// From Send until the sheet is gone, so its button never offers to send again. Off again after a failed send.
    @State private var isSending = false
    @FocusState private var focusedField: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    private enum Field { case title }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                Text(.cameraSendTitle)
                    .font(PaeoniaTypography.collectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                group {
                    row(.justUs, title: .chatsCoupleChatTitle, detail: Text(justUsDetail)) { avatar }
                    divider
                    row(.story, title: .chatHeaderYourStory, detail: Text(.cameraSendStoryDetail)) {
                        CameraSendIcon(systemName: "circle.inset.filled")
                    }
                    divider
                    memories
                }
                if !camera.questions.isEmpty { questions }
            }
            .padding(.top, PaeoniaSpacing.space32)
            .padding(.bottom, PaeoniaSpacing.space16)
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth()
            .disabled(isSending)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { sendButton }
        .paeoniaScreenBackground()
        .paeoniaBanner(bannerCenter)
        // No taller than the rows need, so the picture shows above them.
        .presentationDetents(
            dynamicTypeSize.isAccessibilitySize
                ? [.large] : [.fraction(camera.questions.isEmpty ? 0.6 : 0.82), .large]
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(.paeoniaBackgroundPrimary)
        .interactiveDismissDisabled(isSending)
    }

    // MARK: - Rows

    private var isKept: Bool {
        isInMemories || camera.choice.places.contains(.justUs) && camera.choice.places.contains(.memories)
    }

    /// The picture doesn't go away when it is also a memory, so the row doesn't say so.
    private var justUsDetail: LocalizedStringResource {
        isKept ? .cameraSendJustUsKept : .cameraSendJustUsOnce
    }

    private var avatar: some View {
        PaeoniaDecoratedAvatar(
            mediaAssetID: camera.people.partnerPhotoAssetID,
            name: camera.people.partnerName,
            tint: .paeoniaPartner,
            size: CameraSendIcon.size,
            decoration: .none
        )
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var memories: some View {
        let isTicked = camera.choice.places.contains(.memories)
        row(
            .memories, title: .mainTabMemories,
            detail: Text(isInMemories ? .cameraSendMemoriesSaved : .cameraSendMemoriesDetail),
            isDone: isInMemories
        ) {
            CameraSendIcon(systemName: MainTab.memories.systemImage)
        }
        if isTicked {
            MemoryTextField(
                text: $camera.choice.memoryTitle,
                placeholder: .memoriesEditorTitlePlaceholder,
                isFocused: $focusedField,
                field: .title,
                lineLimit: nil,
                characterLimit: MemoryDataService.titleCharacterLimit,
                placement: .card,
                onReturn: { focusedField = nil }
            )
            .submitLabel(.done)
            .padding(.leading, CameraSendIcon.size + PaeoniaSpacing.space12)
            .padding([.horizontal, .bottom], PaeoniaSpacing.space12)
            .transition(.opacity)
            .accessibilityIdentifier("camera.send.memoryTitle")
        }
    }

    private var questions: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.cameraSendQuestions)
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityAddTraits(.isHeader)
                .paeoniaLabelInset()
            group {
                ForEach(camera.questions) { question in
                    if question != camera.questions.first { divider }
                    row(
                        .question(question.id), title: Text(verbatim: question.title),
                        detail: Text(verbatim: Self.day(question.date))
                    ) { CameraSendIcon(systemName: "bubble.left.fill") }
                }
            }
        }
    }

    private static func day(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? String(localized: .memoriesCameraToday) : ChatRowTimestamp.text(for: date)
    }

    private func group(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: rows)
            .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.card, style: .continuous))
    }

    private var divider: some View {
        Divider()
            .overlay(Color.paeoniaTextTertiary.paeoniaShade(.subtle))
            .padding(.leading, PaeoniaSpacing.space12 * 2 + CameraSendIcon.size)
            .padding(.trailing, PaeoniaSpacing.space12)
    }

    private func row(
        _ place: CameraPlace, title: LocalizedStringResource, detail: Text, isDone: Bool = false,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        row(place, title: Text(title), detail: detail, isDone: isDone, icon: icon)
    }

    private func row(
        _ place: CameraPlace, title: Text, detail: Text, isDone: Bool = false, @ViewBuilder icon: () -> some View
    ) -> some View {
        let isTicked = isDone || camera.choice.places.contains(place)
        return Button { toggle(place) } label: {
            HStack(spacing: PaeoniaSpacing.space12) {
                icon()
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    title
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                    detail
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .contentTransition(.opacity)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isTicked && !isDone ? .paeoniaAccentPrimary : .paeoniaTextTertiary)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(PaeoniaSpacing.space12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(isDone)
        .accessibilityAddTraits(isTicked ? .isSelected : [])
        .accessibilityIdentifier(Self.identifier(place))
    }

    private static func identifier(_ place: CameraPlace) -> String {
        switch place {
        case .justUs: "camera.send.justUs"
        case .story: "camera.send.story"
        case .memories: "camera.send.memories"
        case .question: "camera.send.question"
        }
    }

    private func toggle(_ place: CameraPlace) {
        PaeoniaHaptics.selection()
        if place == .memories { focusedField = nil }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { camera.choice.toggle(place) }
    }

    private var sendButton: some View {
        Button {
            // VoiceOver can press it while it loads.
            guard !isSending else { return }
            focusedField = nil
            isSending = true
            Task { isSending = await onSend() }
        } label: { Text(.dailyChatComposerSend) }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSending))
            .disabled(camera.choice.places.isEmpty)
            .accessibilityIdentifier("camera.send.send")
            // A new button once it has sent, so `MemoryMoment` never takes a picture of a half faded spinner.
            .id(camera.hasSent)
            .paeoniaBannerBottomEdge()
            .paeoniaReadableWidth()
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.vertical, PaeoniaSpacing.space12)
            .onboardingBottomBarFade()
    }
}

/// A row's symbol on a round plum tile, as wide as the partner's picture in the row above.
private struct CameraSendIcon: View {
    let systemName: String

    static let size: CGFloat = 40

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(width: Self.size, height: Self.size)
            .background(Color.paeoniaAccentWell, in: .circle)
            .accessibilityHidden(true)
    }
}
