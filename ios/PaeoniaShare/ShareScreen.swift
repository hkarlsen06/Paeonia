import PaeoniaDesign
import SwiftUI

/// "Send to" in the share menu, with the places and the words of the camera's own list (`CameraSendSheet`).
struct ShareScreen: View {
    struct Actions {
        let close: () -> Void
        let finish: () -> Void
        let openApp: () -> Void
    }

    @Bindable var model: ShareModel
    let actions: Actions

    @FocusState private var isTitleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let markHeight: CGFloat = 72

    var body: some View {
        VStack(spacing: 0) {
            bar(showsTitle: model.screen == .choosing && !model.isLocked)
            // Nothing of it is made while the menu is locked.
            if model.isLocked { Spacer() } else { content }
        }
        .paeoniaScreenBackground()
        .accessibilityHidden(model.isCovered || model.isLocked)
        .overlay { if model.isCovered || model.isLocked { cover } }
        .onChange(of: model.isCovered) { if model.isCovered { isTitleFocused = false } }
        .preferredColorScheme(.dark)
        .tint(.paeoniaAccentPrimary)
        .task { await model.start() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.screen {
        case .waiting: Spacer()
        case .closed: message(.shareClosedMessage, button: .shareClosedButton, action: actions.openApp)
        case .unsupported: message(.shareUnsupportedMessage, button: .shareClose, action: actions.close)
        case .tooMany: message(.shareTooManyMessage, button: .shareClose, action: actions.close)
        case .choosing: list
        }
    }

    /// The mark is one view in the middle of the whole menu, covered or locked, so it never moves. The lock's words
    /// and buttons fade in when the person has to unlock by hand.
    private var cover: some View {
        ZStack {
            Color.paeoniaBackgroundPrimary
                .overlay { PaeoniaMarkView().frame(height: Self.markHeight) }
                .ignoresSafeArea()
            PaeoniaAroundMark(clearance: Self.markHeight / 2 + PaeoniaSpacing.space24) {
                Text(.shareLockedTitle)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
            } action: {
                Button { Task { await model.unlock() } } label: { Text(.shareLockedButton) }
                    .buttonStyle(ShareButtonStyle())
                    .accessibilityIdentifier("share.message.button")
            }
            .safeAreaInset(edge: .top, spacing: 0) { bar(showsTitle: false) }
            .opacity(model.needsUnlockByHand ? 1 : 0)
            .allowsHitTesting(model.needsUnlockByHand)
            .accessibilityHidden(!model.needsUnlockByHand)
        }
        .animation(PaeoniaMotion.stateChange, value: model.needsUnlockByHand)
    }

    private func bar(showsTitle: Bool) -> some View {
        HStack {
            Button {
                Task {
                    await model.stopSending()
                    actions.close()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(width: 36, height: 36)
                    .background(.paeoniaSurfacePrimary, in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.paeoniaPressableIcon)
            .accessibilityLabel(Text(.shareClose))
            .accessibilityIdentifier("share.close")
            Spacer()
        }
        .overlay {
            if showsTitle {
                Text(.shareTitle)
                    .font(PaeoniaTypography.collectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.top, PaeoniaSpacing.space12)
    }

    private func message(
        _ text: LocalizedStringResource, button: LocalizedStringResource, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            PaeoniaMarkView()
                .frame(height: Self.markHeight)
            Text(text)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
            Button(action: action) { Text(button) }
                .buttonStyle(ShareButtonStyle())
                .accessibilityIdentifier("share.message.button")
        }
        .padding(.horizontal, PaeoniaSpacing.space24)
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .frame(maxHeight: .infinity)
    }

    // MARK: - Places

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                SharePreview(media: model.media, text: model.content?.text, textGoes: model.text != nil)
                group {
                    row(.justUs, title: Text(.shareJustUs), detail: Text(.shareJustUsDetail), symbol: "heart.fill")
                    if !model.takesOnlyChats {
                        divider
                        row(
                            .story, title: Text(.shareStory),
                            detail: Text(model.fitsStory ? .shareStoryDetail : .shareStoryTooLong),
                            symbol: "circle.inset.filled", isOff: !model.fitsStory)
                        divider
                        memories
                    }
                }
                if !model.questions.isEmpty { questions }
            }
            .padding(.vertical, PaeoniaSpacing.space16)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .paeoniaReadableWidth()
            .disabled(model.isSending)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    @ViewBuilder
    private var memories: some View {
        row(
            .memories, title: Text(.shareMemories), detail: Text(.shareMemoriesDetail),
            symbol: "memories")
        if model.places.contains(.memories) {
            TextField(text: $model.memoryTitle, prompt: Text(.shareMemoryTitle).foregroundStyle(.paeoniaTextTertiary)) {
                Text(.shareMemoryTitle)
            }
            .focused($isTitleFocused)
            .submitLabel(.done)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
            .padding(PaeoniaSpacing.space12)
            .background(.paeoniaBackgroundPrimary, in: .rect(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            .padding(.leading, ShareIcon.size + PaeoniaSpacing.space12)
            .padding([.horizontal, .bottom], PaeoniaSpacing.space12)
            .transition(.opacity)
            .accessibilityIdentifier("share.memoryTitle")
        }
    }

    private var questions: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.shareQuestions)
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityAddTraits(.isHeader)
                .paeoniaLabelInset()
            group {
                ForEach(model.questions) { question in
                    if question != model.questions.first { divider }
                    row(
                        .question(question.id), title: Text(verbatim: question.title),
                        detail: Text(question.date, format: .dateTime.day().month(.wide)), symbol: "bubble.left.fill")
                }
            }
        }
    }

    private func group(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: rows)
            .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.card, style: .continuous))
    }

    private var divider: some View {
        Divider()
            .overlay(Color.paeoniaTextTertiary.paeoniaShade(.subtle))
            .padding(.leading, PaeoniaSpacing.space12 * 2 + ShareIcon.size)
            .padding(.trailing, PaeoniaSpacing.space12)
    }

    private func row(
        _ place: SharedParcel.Place, title: Text, detail: Text, symbol: String, isOff: Bool = false
    ) -> some View {
        let isTicked = model.places.contains(place)
        return Button {
            isTitleFocused = false
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { model.toggle(place) }
        } label: {
            HStack(spacing: PaeoniaSpacing.space12) {
                ShareIcon(systemName: symbol)
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    title.font(PaeoniaTypography.bodyEmphasis).foregroundStyle(.paeoniaTextPrimary)
                    detail.font(PaeoniaTypography.caption).foregroundStyle(.paeoniaTextSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isTicked ? .paeoniaAccentPrimary : .paeoniaTextTertiary)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(PaeoniaSpacing.space12)
            .contentShape(Rectangle())
            .opacity(isOff ? 0.5 : 1)
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(isOff)
        .sensoryFeedback(.selection, trigger: isTicked)
        .accessibilityAddTraits(isTicked ? .isSelected : [])
        .accessibilityIdentifier(Self.identifier(place))
    }

    private static func identifier(_ place: SharedParcel.Place) -> String {
        switch place {
        case .justUs: "share.justUs"
        case .story: "share.story"
        case .memories: "share.memories"
        case .question: "share.question"
        }
    }

    // MARK: - Send

    /// Never that it's sent, because it isn't yet when the share menu closes.
    private var note: LocalizedStringResource {
        if model.isSending { return .sharePreparing }
        return model.sendsByItself ? .shareSendsByItself : .shareWhenOpened
    }

    private var footer: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Button {
                isTitleFocused = false
                Task { if await model.send() { actions.finish() } }
            } label: {
                Text(model.places.isEmpty ? .shareSendJustUs : .shareSend)
            }
            .buttonStyle(ShareButtonStyle(isLoading: model.isSending))
            .disabled(!model.canSend)
            .accessibilityIdentifier("share.send")
            Text(model.problem ?? note)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(model.problem == nil ? .paeoniaTextSecondary : .paeoniaError)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space12)
        .paeoniaReadableWidth()
        .background(.paeoniaBackgroundPrimary)
    }
}

/// What is shared, small, so the person sees that it is the right thing.
private struct SharePreview: View {
    let media: [SharedMedia]
    let text: String?
    /// No when only a story or Memories is ticked. The link then dims where it is, so the list doesn't move.
    let textGoes: Bool

    @ScaledMetric private var height: CGFloat = 96

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if !media.isEmpty { strip }
            if let text { card(text).opacity(textGoes ? 1 : 0.5).disabled(!textGoes) }
        }
    }

    private var strip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) {
                ForEach(media) { item in
                    tile(item).frame(width: height * 0.8, height: height)
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .defaultScrollAnchor(media.count < 4 ? .center : .leading, for: .alignment)
    }

    private func card(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(media.isEmpty ? 4 : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PaeoniaSpacing.space16)
            .background(.paeoniaSurfaceSecondary, in: .rect(cornerRadius: PaeoniaRadius.card, style: .continuous))
    }

    private func tile(_ item: SharedMedia) -> some View {
        Color.paeoniaSurfaceSecondary
            .overlay {
                if let picture = item.picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else if item.state == .loading {
                    ProgressView()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.isVideo, item.state == .ready {
                    Label {
                        Text(Duration.milliseconds(item.durationMs), format: .time(pattern: .minuteSecond))
                    } icon: { Image(systemName: "video.fill") }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(PaeoniaSpacing.space4)
                        .shadow(radius: 3)
                }
            }
            .clipShape(.rect(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(Text(item.isVideo ? .shareVideo : .sharePhoto))
    }
}

/// A row's symbol on a round plum tile, as in the camera's list.
private struct ShareIcon: View {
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

/// The app's filled button. Its own style needs the app's string catalog.
private struct ShareButtonStyle: ButtonStyle {
    var isLoading = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isLit = isEnabled || isLoading
        configuration.label
            .font(PaeoniaTypography.button)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(isLoading ? 0 : 1)
            .overlay { if isLoading { ProgressView().tint(.paeoniaTextInverse) } }
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
            .foregroundStyle(isLit ? .paeoniaTextInverse : .paeoniaTextTertiary)
            .background(
                !isLit ? .paeoniaSurfaceDisabled
                    : configuration.isPressed ? .paeoniaAccentPressed : .paeoniaAccentPrimary,
                in: .rect(cornerRadius: PaeoniaRadius.button, style: .continuous))
            .allowsHitTesting(!isLoading)
    }
}
