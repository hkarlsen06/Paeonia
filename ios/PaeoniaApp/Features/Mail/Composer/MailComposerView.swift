import PhotosUI
import SwiftUI

/// Writing a letter. Pick the envelope, then go through four steps: pick a card, write the note,
/// add a photo if you like, and pick when it arrives. An "Open when" letter has no arrival to
/// pick, so it has three. Every change is kept on the phone, so
/// leaving or a failed send loses nothing. Nothing can change while the letter is sending.
struct MailComposerView: View {
    typealias Step = LetterComposerStep

    let mail: MailViewModel
    let partnerName: String

    @State private var step: Step
    /// The envelope picked before there is a draft to keep it. `.some(nil)` is an ordinary letter.
    @State private var pickedEnvelope: LetterOccasion??
    /// Where the author was when they went back to change the envelope of a letter with a card.
    @State private var stepBeforeEnvelope: Step?
    @State private var isConfirmingDiscard = false
    @State private var pendingPhoto: PhotosPickerItem?
    @State private var closing: ClosingState?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.partnerOverlayHost) private var overlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isNoteFocused: Bool
    /// Each step replaces the last one, with the control VoiceOver was on, so VoiceOver starts
    /// the new step at its heading. The first step opens like any other screen.
    @AccessibilityFocusState(for: .voiceOver) private var isTitleFocused: Bool
    @State private var hasChangedStep = false

    init(mail: MailViewModel, partnerName: String) {
        self.mail = mail
        self.partnerName = partnerName
        _step = State(initialValue: mail.composer.draft?.step ?? .envelope)
    }

    private var composer: LetterComposer { mail.composer }

    /// Sending or discarding clears the draft before the navigation stack
    /// finishes the pop. Keep the labels and choices, never the note or photo.
    private struct ClosingState {
        let choice: LetterDelivery
        let isChange: Bool
        let birthdayArrival: Date?
        let keepsMeeting: Bool
        let movedPastTime: Bool
        let isSending: Bool
    }

    private var isSending: Bool { closing?.isSending == true || composer.isSending }

    var body: some View {
        VStack(spacing: 0) {
            PaeoniaReadableScroll {
                stepContent.padding(.vertical, PaeoniaSpacing.screenTopSpacing)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            // A long template list or photo can be scrolled all the way
            // down. Start the next step at its heading in the first frame.
            .id(step)
            .transition(.opacity)
            if showsActions, !actionsScroll {
                actions
                    .contentMargins(for: .container, edges: .horizontal)
                    .padding(.vertical, PaeoniaSpacing.space12)
                    .background(Color.paeoniaBackgroundPrimary)
                    .paeoniaReadableWidth()
                    .geometryGroup()
                    .paeoniaBannerBottomEdge()
            }
        }
        .paeoniaScreenBackground()
        .partnerOverlayRegion(.writing, isActive: isNoteFocused)
        .keyboardDoneBar(isFocused: isNoteFocused)
        .navigationTitle(Text(isChange ? .mailChangeTitle : .mailComposerTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Hiding Back during a send can pull the title to the edge
            // when the discard label is long. Keep its space until we pop.
            if isSending {
                ToolbarItem(placement: .topBarLeading) {
                    Color.clear
                        .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                        .accessibilityHidden(true)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            if composer.draft != nil || closing != nil {
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        isConfirmingDiscard = true
                    } label: {
                        // The title keeps its room beside the partner's avatar.
                        let showsChanges = isChange && !dynamicTypeSize.isAccessibilitySize
                            && overlay?.toolbarAvatarEdge == nil
                        Text(showsChanges ? .mailComposerDiscardChanges : .mailComposerDiscard)
                            .accessibilityLabel(Text(isChange ? .mailComposerDiscardChanges : .mailComposerDiscard))
                    }
                    .disabled(isSending)
                }
            }
            PresenceToolbarItem()
        }
        .alert(
            Text(isChange ? .mailComposerDiscardChangesTitle : .mailComposerDiscardTitle),
            isPresented: $isConfirmingDiscard
        ) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                keepChoices(sending: false)
                composer.discard()
                dismiss()
            } label: {
                Text(isChange ? .mailComposerDiscardChanges : .mailComposerDiscard)
            }
        } message: {
            if let discardMessage { Text(discardMessage) }
        }
        .navigationBarBackButtonHidden(isSending)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: step)
        .onChange(of: step) {
            hasChangedStep = true
            composer.updateStep(step)
        }
        // The stored draft can arrive after this screen, as when Mail opens while the app starts.
        .onChange(of: composer.draft == nil) { _, hasNoDraft in
            guard !hasNoDraft, step == .template || step == .envelope, let saved = composer.draft?.step,
                  saved != .envelope
            else { return }
            step = saved
        }
        .task { await mail.loadDeliveryOptions() }
    }

    private var stepContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                if let index = steps.firstIndex(of: step) {
                    Text(.mailComposerStep(index + 1, steps.count))
                        .paeoniaEyebrowStyle(foreground: .paeoniaOrnament)
                }
                Text(title)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isTitleFocused)
                    .task { if hasChangedStep { isTitleFocused = true } }
            }
            // The largest text leaves room for one of them, and the author came here to write.
            let writesFirst = step == .note && dynamicTypeSize.isAccessibilitySize
            if !writesFirst { picked }
            content
                .disabled(isSending)
            if writesFirst { picked }
            if showsActions, actionsScroll { actions }
        }
    }

    @ViewBuilder
    private var picked: some View {
        if step != .envelope {
            MailPickedEnvelope(
                occasion: envelope.flatMap(\.self),
                needsUpdateBy: mail.partnerNeedsUpdate && !isSending ? partnerName : nil
            ) {
                if isNoteFocused { PaeoniaKeyboard.dismiss() }
                stepBeforeEnvelope = step
                step = .envelope
            }
            .disabled(isSending)
        }
    }

    /// Stacked at the accessibility text sizes, the buttons would cover the step, so they follow it.
    private var actionsScroll: Bool { dynamicTypeSize.isAccessibilitySize }

    /// The steps after the envelope. One for a moment arrives when it is opened, so it is sent
    /// from the photo step.
    private var steps: [Step] {
        let isForLater = envelope.flatMap(\.self) != nil
        return isForLater ? [.template, .note, .photo] : [.template, .note, .photo, .delivery]
    }

    /// Nil until the author picked one.
    private var envelope: LetterOccasion?? {
        if let delivery = closing?.choice ?? composer.draft?.content.delivery { return .some(delivery.occasion) }
        return pickedEnvelope
    }

    /// Cards and envelopes go on when they are tapped. Only the author's own line needs a button.
    private var showsActions: Bool {
        switch step {
        case .template: false
        case .envelope: envelope.flatMap(\.self)?.isOwn == true
        case .note, .photo, .delivery: true
        }
    }

    private func pickEnvelope(_ occasion: LetterOccasion?) {
        pickedEnvelope = .some(occasion)
        composer.pickEnvelope(occasion)
    }

    /// Goes on to the cards, or back to where the author was when the letter already has one. An
    /// "Open when" letter has no delivery step to go back to.
    private func leaveEnvelope() {
        if isNoteFocused { PaeoniaKeyboard.dismiss() }
        guard let draft = composer.draft, draft.awaitsCard != true else {
            step = .template
            return
        }
        let before = stepBeforeEnvelope ?? .note
        step = steps.contains(before) ? before : steps.last ?? .note
    }

    private func chose(_ template: LetterTemplate) {
        if let pickedEnvelope { composer.pickEnvelope(pickedEnvelope) }
        step = .note
    }

    private var isChange: Bool {
        closing?.isChange ?? (composer.draft?.changing != nil)
    }

    /// A change whose save may have landed can't promise that the letter stays as it was.
    private var discardMessage: LocalizedStringResource? {
        guard isChange else { return nil }
        return composer.draft?.unconfirmed == true
            ? .mailComposerDiscardChangesMaybeSavedMessage
            : .mailComposerDiscardChangesMessage
    }

}

extension MailComposerView {
    private var hasPhoto: Bool {
        composer.draft?.content.photo != nil || composer.draft?.content.storedPhotoID != nil
    }

    private var title: LocalizedStringResource {
        switch step {
        case .envelope: .mailEnvelopeTitle
        case .template: .mailComposerTemplateTitle
        case .note: .mailComposerNoteTitle
        case .photo: .mailComposerPhotoTitle
        case .delivery: .mailComposerDeliveryTitle
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .envelope:
            MailEnvelopeStep(
                picked: envelope, partnerName: partnerName, partnerNeedsUpdate: mail.partnerNeedsUpdate,
                isWriting: $isNoteFocused,
                onPick: {
                    pickEnvelope($0)
                    leaveEnvelope()
                },
                onWrite: pickEnvelope
            )
        case .template:
            let selected = composer.draft.flatMap { $0.awaitsCard == true ? nil : $0.content.templateKey }
            MailTemplatePicker(selected: selected) { template in
                if composer.choose(template) {
                    chose(template)
                } else {
                    Task { if await mail.readDraft(thenChoose: template) { chose(template) } }
                }
            }
        case .note:
            MailNoteEditor(
                text: Binding(get: { composer.draft?.content.body ?? "" }, set: { composer.updateBody($0) }),
                partnerName: partnerName,
                isFocused: $isNoteFocused
            )
        case .photo:
            MailPhotoStep(
                photo: composer.photo,
                picked: composer.draft?.content.photo,
                storedPhotoID: composer.draft?.content.storedPhotoID,
                letterID: composer.draft?.changing,
                isMissing: composer.isPhotoMissing,
                isPreparing: composer.isPreparingPhoto || pendingPhoto != nil,
                item: $pendingPhoto,
                onPick: { await mail.pickPhoto($0) },
                onRemove: composer.removePhoto
            )
        case .delivery:
            MailDeliveryPicker(
                delivery: Binding(
                    get: { closing?.choice ?? composer.draft?.content.delivery ?? .now },
                    set: { composer.updateDelivery($0) }
                ),
                partnerName: partnerName,
                options: mail.deliveryOptions,
                optionsFailure: mail.deliveryOptionsFailure,
                retryOptions: { Task { await mail.loadDeliveryOptions() } },
                movedPastTime: closing?.movedPastTime ?? composer.movedPastTime,
                birthdayArrival: closing?.birthdayArrival ?? composer.draft?.birthdayArrival,
                keepsMeeting: closing?.keepsMeeting ?? mail.keepsMeeting
            )
            .onAppear {
                mail.suggestDelivery()
                composer.moveTimeIfPassed()
            }
        }
    }

    /// Side by side, or stacked at the accessibility text sizes so neither label is cut off.
    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        let index = steps.firstIndex(of: step) ?? 0
        return layout {
            // The navigation bar leaves the draft. This button moves within it.
            if index > 0 { back(to: index - 1) }
            forward
        }
        .paeoniaMarginOffset()
    }

    private func back(to index: Int) -> some View {
        Button {
            if isNoteFocused { PaeoniaKeyboard.dismiss() }
            step = steps[index]
        } label: {
            Label {
                Text(.mailComposerStep(index + 1, steps.count))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "chevron.backward")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
        .disabled(isSending)
        .accessibilityLabel(Text(.mailComposerBack))
        .accessibilityValue(Text(.mailComposerStep(index + 1, steps.count)))
        .accessibilityIdentifier("mail.composer.back")
    }

    /// The draft's choice of arrival must be one the delivery step offers now. The next meeting
    /// needs the options, since only they say whether it can be picked.
    private var canSend: Bool {
        guard let content = composer.draft?.content, content.canSend, !isSending else { return false }
        if case let .openWhen(occasion) = content.delivery { return occasion.isWritten && !mail.partnerNeedsUpdate }
        if content.delivery == .together, mail.keepsMeeting { return true }
        return mail.deliveryOptions?.allows(content.delivery) ?? (content.delivery != .together)
    }

    private var photoIsReady: Bool {
        !composer.isPhotoMissing && !composer.isPreparingPhoto && pendingPhoto == nil
    }

    private func keepChoices(sending: Bool) {
        guard let draft = composer.draft else { return }
        closing = ClosingState(
            choice: draft.content.delivery, isChange: draft.changing != nil, birthdayArrival: draft.birthdayArrival,
            keepsMeeting: mail.keepsMeeting, movedPastTime: composer.movedPastTime, isSending: sending
        )
    }

    private func send() {
        guard canSend else { return }
        keepChoices(sending: true)
        Task {
            await mail.send()
            if composer.sentLetterID == nil || composer.draft != nil { closing = nil }
        }
    }

    /// Send on the last step, Next or Skip before it.
    @ViewBuilder
    private var forward: some View {
        if step == steps.last {
            Button(action: send) {
                Text(isChange ? .mailComposerSaveChanges : .mailComposerSend)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSending))
            .disabled(!canSend || (step == .photo && !photoIsReady))
            .accessibilityIdentifier("mail.composer.send")
        } else {
            Button {
                if step == .envelope { return leaveEnvelope() }
                // Resign the editor while it's still on screen, so the
                // keyboard travels with the buttons as the next step opens.
                if isNoteFocused { PaeoniaKeyboard.dismiss() }
                let next = steps.firstIndex(of: step).map { $0 + 1 } ?? 0
                step = steps[min(next, steps.count - 1)]
            } label: {
                Text(step == .photo && !hasPhoto ? .mailComposerSkip : .mailComposerNext)
                    .contentTransition(.identity)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .disabled(
                (step == .note && composer.draft?.content.canSend != true)
                    || (step == .photo && !photoIsReady)
                    || (step == .envelope && envelope.flatMap(\.self)?.isWritten != true)
            )
            .accessibilityIdentifier("mail.composer.next")
        }
    }
}
