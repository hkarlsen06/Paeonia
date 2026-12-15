import PhotosUI
import SwiftUI

/// Writing a letter in four steps. Pick a card, write the note, add a photo if you like, and
/// pick when it arrives. Every change is kept on the phone, so leaving or a failed send loses
/// nothing. Nothing can change while the letter is sending.
struct MailComposerView: View {
    typealias Step = LetterComposerStep

    let mail: MailViewModel
    let partnerName: String
    let onSent: () -> Void

    @State private var step: Step
    @State private var isConfirmingDiscard = false
    @State private var pendingPhoto: PhotosPickerItem?
    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isNoteFocused: Bool

    init(mail: MailViewModel, partnerName: String, onSent: @escaping () -> Void) {
        self.mail = mail
        self.partnerName = partnerName
        self.onSent = onSent
        _step = State(initialValue: mail.composer.draft?.step ?? .template)
    }

    private var composer: LetterComposer { mail.composer }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                        Text(.mailComposerStep(step.rawValue + 1, Step.allCases.count))
                            .paeoniaEyebrowStyle(foreground: .paeoniaOrnament)
                            .paeoniaRollingNumber(Double(step.rawValue + 1))
                        Text(title)
                            .font(PaeoniaTypography.collectionHeroTitle)
                            .foregroundStyle(.paeoniaTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                            .accessibilityAddTraits(.isHeader)
                    }
                    content
                        .disabled(composer.isSending)
                        .transition(.opacity)
                }
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.vertical, PaeoniaSpacing.screenTopSpacing)
                .paeoniaReadableWidth(PaeoniaSpacing.readableContentWidth)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            if step != .template {
                actions
                    .paeoniaReadableWidth()
                    .paeoniaBannerBottomEdge()
            }
        }
        .paeoniaScreenBackground()
        .keyboardDoneBar(isFocused: isNoteFocused)
        .navigationTitle(Text(isChange ? .mailChangeTitle : .mailComposerTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if composer.draft != nil {
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        isConfirmingDiscard = true
                    } label: {
                        Text(isChange ? .mailComposerDiscardChanges : .mailComposerDiscard)
                    }
                    .disabled(composer.isSending)
                }
            }
        }
        .alert(
            Text(isChange ? .mailComposerDiscardChangesTitle : .mailComposerDiscardTitle),
            isPresented: $isConfirmingDiscard
        ) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                composer.discard()
                dismiss()
            } label: {
                Text(isChange ? .mailComposerDiscardChanges : .mailComposerDiscard)
            }
        } message: {
            if let discardMessage { Text(discardMessage) }
        }
        .navigationBarBackButtonHidden(composer.isSending)
        // The letter reached the server, from this send or one whose answer was lost.
        .onChange(of: composer.sentLetterID) { _, sent in
            guard sent != nil else { return }
            if bannerCenter.content?.style == .error { bannerCenter.dismiss() }
            onSent()
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: step)
        .onChange(of: step) { composer.updateStep(step) }
        // The stored draft can arrive after this screen, as when Mail opens while the app starts.
        .onChange(of: composer.draft == nil) { _, hasNoDraft in
            if !hasNoDraft, step == .template, let saved = composer.draft?.step { step = saved }
        }
        .task { await mail.loadDeliveryOptions() }
    }

    private var isChange: Bool {
        composer.draft?.changing != nil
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
                composer.choose(template)
                step = .note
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
                    get: { composer.draft?.content.delivery ?? .now },
                    set: { composer.updateDelivery($0) }
                ),
                partnerName: partnerName,
                options: mail.deliveryOptions,
                optionsFailure: mail.deliveryOptionsFailure,
                retryOptions: { Task { await mail.loadDeliveryOptions() } },
                movedPastTime: composer.movedPastTime,
                birthdayArrival: composer.draft?.birthdayArrival,
                keepsMeeting: mail.keepsMeeting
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
        return layout {
            // The navigation bar leaves the draft. This button moves within it.
            Button {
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
            .disabled(composer.isSending)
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
        guard let content = composer.draft?.content, content.canSend, !composer.isSending else { return false }
        if content.delivery == .together, mail.keepsMeeting { return true }
        return mail.deliveryOptions?.allows(content.delivery) ?? (content.delivery != .together)
    }

    /// Send on the last step, Next or Skip before it.
    @ViewBuilder
    private var forward: some View {
        if step == .delivery {
            Button {
                Task { await mail.send() }
            } label: {
                Text(isChange ? .mailComposerSaveChanges : .mailComposerSend)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: composer.isSending))
            .disabled(!canSend)
            .accessibilityIdentifier("mail.composer.send")
        } else {
            Button {
                step = Step(rawValue: step.rawValue + 1) ?? .delivery
            } label: {
                Text(step == .photo && !hasPhoto ? .mailComposerSkip : .mailComposerNext)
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
