import PhotosUI
import SwiftUI

/// Writing a letter in four steps. Pick a card, write the note, add a photo if you like, and
/// pick when it arrives. Every change is kept on the phone, so leaving or a failed send loses
/// nothing. Nothing can change while the letter is sending.
struct MailComposerView: View {
    typealias Step = LetterComposerStep

    let mail: MailViewModel
    let partnerName: String

    @State private var step: Step
    @State private var isConfirmingDiscard = false
    @State private var pendingPhoto: PhotosPickerItem?
    @State private var closing: ClosingState?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isNoteFocused: Bool
    /// Each step replaces the last one, with the control VoiceOver was on, so VoiceOver starts
    /// the new step at its heading. The first step opens like any other screen.
    @AccessibilityFocusState(for: .voiceOver) private var isTitleFocused: Bool
    @State private var hasChangedStep = false

    init(mail: MailViewModel, partnerName: String) {
        self.mail = mail
        self.partnerName = partnerName
        _step = State(initialValue: mail.composer.draft?.step ?? .template)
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
            if step != .template {
                actions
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
                        let showsChanges = isChange && !dynamicTypeSize.isAccessibilitySize
                        Text(showsChanges ? .mailComposerDiscardChanges : .mailComposerDiscard)
                            .accessibilityLabel(Text(isChange ? .mailComposerDiscardChanges : .mailComposerDiscard))
                    }
                    .disabled(isSending)
                }
            }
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
            if !hasNoDraft, step == .template, let saved = composer.draft?.step { step = saved }
        }
        .task { await mail.loadDeliveryOptions() }
    }

    private var stepContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                Text(.mailComposerStep(step.rawValue + 1, Step.allCases.count))
                    .paeoniaEyebrowStyle(foreground: .paeoniaOrnament)
                Text(title)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isTitleFocused)
                    .task { if hasChangedStep { isTitleFocused = true } }
            }
            content
                .disabled(isSending)
        }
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

    private var hasPhoto: Bool {
        composer.draft?.content.photo != nil || composer.draft?.content.storedPhotoID != nil
    }

    private var title: LocalizedStringResource {
        switch step {
        case .template: .mailComposerTemplateTitle
        case .note: .mailComposerNoteTitle
        case .photo: .mailComposerPhotoTitle
        case .delivery: .mailComposerDeliveryTitle
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .template:
            MailTemplatePicker(selected: composer.draft?.content.templateKey) { template in
                if composer.choose(template) {
                    step = .note
                } else {
                    Task { if await mail.readDraft(thenChoose: template) { step = .note } }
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
}

extension MailComposerView {
    /// Side by side, or stacked at the accessibility text sizes so neither label is cut off.
    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return layout {
            // The navigation bar leaves the draft. This button moves within it.
            Button {
                if isNoteFocused { PaeoniaKeyboard.dismiss() }
                step = Step(rawValue: step.rawValue - 1) ?? .template
            } label: {
                Label {
                    Text(.mailComposerStep(step.rawValue, Step.allCases.count))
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
            .accessibilityValue(Text(.mailComposerStep(step.rawValue, Step.allCases.count)))
            .accessibilityIdentifier("mail.composer.back")
            forward
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space12)
        .background(Color.paeoniaBackgroundPrimary)
    }

    /// The draft's choice of arrival must be one the delivery step offers now. The next meeting
    /// needs the options, since only they say whether it can be picked.
    private var canSend: Bool {
        guard let content = composer.draft?.content, content.canSend, !isSending else { return false }
        if content.delivery == .together, mail.keepsMeeting { return true }
        return mail.deliveryOptions?.allows(content.delivery) ?? (content.delivery != .together)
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
        if step == .delivery {
            Button(action: send) {
                Text(isChange ? .mailComposerSaveChanges : .mailComposerSend)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSending))
            .disabled(!canSend)
            .accessibilityIdentifier("mail.composer.send")
        } else {
            Button {
                // Resign the editor while it's still on screen, so the
                // keyboard travels with the buttons as the next step opens.
                if isNoteFocused { PaeoniaKeyboard.dismiss() }
                step = Step(rawValue: step.rawValue + 1) ?? .delivery
            } label: {
                Text(step == .photo && !hasPhoto ? .mailComposerSkip : .mailComposerNext)
                    .contentTransition(.identity)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .disabled(
                (step == .note && composer.draft?.content.canSend != true)
                    || (step == .photo && (composer.isPhotoMissing || composer.isPreparingPhoto || pendingPhoto != nil))
            )
            .accessibilityIdentifier("mail.composer.next")
        }
    }
}
