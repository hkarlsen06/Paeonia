import PhotosUI
import SwiftUI

/// The chat's composer. The field, the reply banner, and the attachment drawer follow
/// Tidex's chat. With an empty field the round button records a voice message instead of
/// sending, using the same recorder as voice answers.
///
/// Recording: tap the microphone to start, Stop to review, or the bin to
/// throw it away. A take that hits the one-minute limit stops by itself and waits,
/// so it can be played back before sending.
///
/// Editing, like Tidex: the field takes the message's text under an "Editing message"
/// banner, and whatever was typed before waits until the edit is saved or cancelled.
struct ThreadChatComposer: View {
    let text: Binding<String>
    let replyPreview: ThreadChatReplyPreview?
    /// The sent message whose text the field is changing.
    let editingMessage: ThreadChatMessage?
    /// Changes when the field should take focus.
    let focusRequest: Int
    let onCancelReply: () -> Void
    let onCancelEdit: () -> Void
    let onSaveEdit: (String) async -> ThreadChatViewModel.EditOutcome
    let onSendText: (String) async -> Bool
    let onSendAttachments: (String, [ThreadChatAttachment]) async -> Bool
    let onSendVoice: (URL, Int, String) async -> Bool
    let beginVoiceDraft: () -> ThreadChatVoiceDraftEditing?
    let beginAttachmentDraft: () -> ThreadChatAttachmentDraftEditing?
    let onTextChanged: (String) -> Void
    /// Opens the camera for a photo or video the partner can open once. Nil hides the button.
    var onOpenViewOnceCamera: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.threadChatUsesPartialHeight) private var usesPartialHeight
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PaeoniaBannerCenter.self) var bannerCenter
    /// Voice messages cannot record while a call is on.
    @Environment(CallCenter.self) private var callCenter: CallCenter?
    @FocusState var isFocused: Bool
    @State var recorder = DailyVoiceRecorder()
    @State var recordedPreviewData: Data?
    @State var voiceTranscript = ""
    @AccessibilityPresentation(.media) var showsMediaAlternatives
    @State var voiceDraftEditing: ThreadChatVoiceDraftEditing?
    @State var staging = ThreadChatAttachmentStaging()
    @State var isSubmitting = false
    /// Set when the microphone is tapped during a call, which explains why nothing records.
    /// Each tap starts the hint's time again.
    @State var callRecordHint: UUID?
    /// What the field held before an edit started, put back when the edit ends.
    @State private var draftBeforeEdit: String?
    @Namespace private var glassNamespace

    static let controlHeight = PaeoniaSpacing.buttonHeight
    static let cornerRadius = PaeoniaRadius.radius24

    /// A tall draft and its attachments must share the space left by the keyboard, even
    /// in a chat that occupies only the lower part of the screen.
    private var scrollsAllRows: Bool {
        usesPartialHeight || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    @ViewBuilder
    private var composer: some View {
        if scrollsAllRows {
            PaeoniaFittingScroll { rows }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
        } else {
            // Keep the field still when a reply, edit or attachment row appears above it.
            rows.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if editingMessage != nil {
                ThreadChatEditBanner(onCancel: cancelEdit)
                    .disabled(isSubmitting)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            } else if let replyPreview {
                replyBanner(replyPreview)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
            if let notice {
                Text(notice)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, PaeoniaSpacing.space8)
                    .transition(.opacity)
            }
            if recorder.setback == .permissionDenied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text(.commonOpenSettings)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
            }
            if !staging.staged.isEmpty || staging.isProcessing {
                ThreadChatStagedAttachmentsRow(staging: staging)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
            }
            if scrollsAllRows { fieldAndDrawer } else { fieldScrollView }
        }
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.top, PaeoniaSpacing.space4)
        .padding(.bottom, PaeoniaSpacing.space8)
    }

    var body: some View {
        composer
            .animation(reduceMotion ? nil : PaeoniaMotion.composerBar, value: replyPreview)
            .animation(reduceMotion ? nil : PaeoniaMotion.composerBar, value: editingMessage?.id)
            .animation(reduceMotion ? nil : PaeoniaMotion.composerBar, value: mode)
            .animation(reduceMotion ? nil : PaeoniaMotion.composerBar, value: staging.staged.map(\.id))
            .animation(reduceMotion ? nil : PaeoniaMotion.composerBar, value: staging.isDrawerOpen)
            .onChange(of: focusRequest) { isFocused = true }
            .onChange(of: editingMessage?.id) { oldID, newID in
                guard newID != nil, let editingMessage else { return }
                if oldID == nil { draftBeforeEdit = text.wrappedValue }
                staging.isDrawerOpen = false
                text.wrappedValue = editingMessage.body
            }
            .onChange(of: text.wrappedValue) { _, newText in
                onTextChanged(newText)
                saveAttachmentDraftCaption()
            }
            // Typing closes the drawer. Opening the drawer puts the keyboard away.
            .onChange(of: isFocused) { _, focused in if focused { staging.isDrawerOpen = false } }
            .onChange(of: staging.isDrawerOpen) { _, isOpen in if isOpen { isFocused = false } }
            .photosPicker(
                isPresented: $staging.isShowingLibrary,
                selection: $staging.pickerItems,
                maxSelectionCount: staging.librarySelectionLimit,
                matching: .any(of: [.images, .videos]),
                photoLibrary: .shared()
            )
            .fullScreenCover(isPresented: $staging.isShowingCamera) {
                DailyCameraPicker(onCapture: staging.addCameraPhoto)
                    .ignoresSafeArea()
            }
            .onChange(of: recorder.setback) { _, setback in
                switch setback {
                case .startFailed:
                    bannerCenter.show(.error(message: String(localized: .dailyVoiceErrorStartFailed)))
                case .takeTooShort:
                    AccessibilityNotification.Announcement(String(localized: .dailyChallengeVoiceTooShort)).post()
                case .permissionDenied, nil:
                    break
                }
            }
            .onAppear {
                restoreRecording()
                restoreAttachmentDraft()
            }
            .task(id: callRecordHint) {
                guard callRecordHint != nil else { return }
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { callRecordHint = nil }
            }
            .onChange(of: voiceTranscript) { _, _ in saveRecordingDraft() }
            .onChange(of: recorder.phase) { _, phase in
                if phase == .recorded {
                    refreshRecordedPreviewData()
                    saveRecordingDraft()
                } else {
                    recordedPreviewData = nil
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    staging.flushPendingDraft()
                }
            }
            .onDisappear {
                recorder.finishForDisappear()
                saveRecordingDraft()
                if !staging.staged.isEmpty || !text.wrappedValue.isEmpty {
                    saveAttachmentDraftCaption(immediately: true)
                } else {
                    staging.flushPendingDraft()
                }
            }
    }

    private enum Mode: Equatable {
        case text
        case recording
        case review
    }

    private var mode: Mode {
        switch recorder.phase {
        case .idle: .text
        case .starting, .recording: .recording
        case .recorded: .review
        }
    }

    private var notice: LocalizedStringResource? {
        if callRecordHint != nil {
            return .callsRecordAfterCall
        }
        return switch recorder.setback {
        case .permissionDenied: .dailyChatComposerPermissionDenied
        case .takeTooShort: .dailyChallengeVoiceTooShort
        case .startFailed, nil: lengthNotice ?? staging.notice
        }
    }

    var isRecordingBlockedByCall: Bool { callCenter?.isInCall == true }
}

// MARK: - Field

extension ThreadChatComposer {
    private var fieldAndDrawer: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            GlassEffectContainer {
                // The modes overlap while they change, so the field's glass turns into the
                // recorder's in place.
                ZStack(alignment: .bottom) { field }
            }
            if staging.isDrawerOpen, mode == .text {
                ThreadChatAttachmentDrawer(staging: staging)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    /// A drag down on the composer dismisses the keyboard the same way a drag on the
    /// list does. The scroll itself is cancelled, so only the keyboard follows the finger.
    private var fieldScrollView: some View {
        ScrollView {
            fieldAndDrawer
                .fixedSize(horizontal: false, vertical: true)
                .visualEffect { content, proxy in
                    content.offset(y: -proxy.frame(in: .scrollView).minY)
                }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Text

    private var trimmedText: String {
        text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Something to send: text, picked attachments, or both.
    private var canSend: Bool {
        (!trimmedText.isEmpty || !staging.staged.isEmpty) && !staging.isProcessing && !isTooLong
    }

    private var textField: some View {
        HStack(alignment: .bottom, spacing: PaeoniaSpacing.space8) {
            // An edit only changes text, so there is nothing to attach.
            if editingMessage == nil {
                Button {
                    staging.isDrawerOpen.toggle()
                    PaeoniaHaptics.selection()
                } label: {
                    Image(systemName: staging.isDrawerOpen ? "xmark" : "plus")
                        .font(.system(size: 16, weight: .bold))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .glassEffectID(Self.attachGlass, in: glassNamespace)
                .accessibilityLabel(Text(staging.isDrawerOpen ? .commonClose : .dailyChatComposerAddPhoto))
                .padding(.bottom, 4)
            }
            composerCapsule
        }
    }

    private var composerCapsule: some View {
        HStack(alignment: .bottom, spacing: PaeoniaSpacing.space8) {
            PaeoniaMultilineTextField(
                text: text,
                label: .dailyChatComposerPlaceholder,
                prompt: Text(.dailyChatComposerPlaceholder).foregroundStyle(.paeoniaTextSecondary)
            )
            .textFieldStyle(.plain)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 1...3 : 1...7)
            .focused($isFocused)
            .accessibilityIdentifier("chat.composer.field")
            .pastingAttachments(into: staging, isEnabled: editingMessage == nil)
            // While an edit saves, the text stays as sent, so the result can't overwrite new typing.
            .disabled(editingMessage != nil && isSubmitting)
            .padding(.vertical, PaeoniaSpacing.space12 + 2)
            .frame(minHeight: Self.controlHeight)

            trailingButton
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: trimmedText.isEmpty)
        .padding(.leading, PaeoniaSpacing.space16)
        .padding(.trailing, PaeoniaSpacing.space4)
        .frame(minHeight: Self.controlHeight)
        .background { capsuleTapArea }
        .paeoniaGlassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .glassEffectID(Self.fieldGlass, in: glassNamespace)
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.paeoniaAccentPrimary.paeoniaShade(.strong), lineWidth: PaeoniaRadius.strokeDefault)
                .animation(PaeoniaMotion.buttonPress) { $0.opacity(isFocused ? 1 : 0) }
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Pieces

extension ThreadChatComposer {
    /// The capsule, the recording bar and the take share one glass, so each grows out of the last.
    private static let fieldGlass = "field"
    private static let attachGlass = "attach"

    @ViewBuilder
    private var field: some View {
        switch mode {
        case .text: textField
        case .recording: recordingBar.glassEffectID(Self.fieldGlass, in: glassNamespace)
        case .review: reviewBar.glassEffectID(Self.fieldGlass, in: glassNamespace)
        }
    }

    /// The whole capsule focuses the field, not just the text. The tap sits behind the field
    /// and hidden from VoiceOver, so the field stays a text field and VoiceOver focuses it directly.
    private var capsuleTapArea: some View {
        Color.clear
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .onTapGesture { isFocused = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityHidden(true)
    }

    /// The mic while the field is empty, with the view-once camera after it, and the send
    /// button otherwise. A full-height slot centers it on one line and keeps it at the bottom
    /// when the text grows.
    private var trailingButton: some View {
        Group {
            if editingMessage != nil {
                roundButton(
                    systemImage: "checkmark",
                    label: .dailyChatComposerSaveEdit,
                    isProminent: true,
                    isBusy: isSubmitting,
                    action: saveEdit
                )
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(trimmedText.isEmpty || isTooLong)
            } else if trimmedText.isEmpty, staging.staged.isEmpty, !staging.isProcessing {
                microphoneAndCamera
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            } else {
                sendButton
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            }
        }
        .frame(height: Self.controlHeight)
    }

    private var sendButton: some View {
        roundButton(
            systemImage: "arrow.up",
            label: .dailyChatComposerSend,
            isProminent: true,
            isBusy: isSubmitting || staging.isProcessing,
            action: sendText
        )
        .accessibilityIdentifier("chat.composer.send")
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSend)
    }

    // MARK: - Length

    private static let lengthNoticeThreshold = 200

    /// The server counts code points, so one emoji made of several counts as several.
    private var textLength: Int {
        trimmedText.unicodeScalars.count
    }

    private var isTooLong: Bool {
        textLength > ThreadChatViewModel.maximumMessageLength
    }

    /// What is left to type once the text nears the limit, and how much to cut once past it.
    private var lengthNotice: LocalizedStringResource? {
        let left = ThreadChatViewModel.maximumMessageLength - textLength
        if left < 0 { return .dailyChatComposerTooLong((-left).formatted()) }
        if left <= Self.lengthNoticeThreshold { return .commonCharactersLeft(left) }
        return nil
    }

    private func sendText() {
        let body = trimmedText
        let attachments = staging.attachments
        let sentAttachments = staging.staged
        let originalText = text.wrappedValue
        guard canSend, !isSubmitting else { return }
        isSubmitting = true
        Task {
            let sent = attachments.isEmpty ? await onSendText(body) : await onSendAttachments(body, attachments)
            if sent {
                // Keep anything typed, picked or described while this send was being saved.
                if text.wrappedValue == originalText { text.wrappedValue = "" }
                staging.removeSent(sentAttachments)
                saveAttachmentDraftCaption()
            }
            isSubmitting = false
        }
    }

    // MARK: - Editing

    private func saveEdit() {
        let body = trimmedText
        guard !body.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        Task {
            switch await onSaveEdit(body) {
            case .saved:
                text.wrappedValue = draftBeforeEdit ?? ""
                draftBeforeEdit = nil
            case .failed:
                break
            case .windowClosed:
                // Both texts stay, so nothing typed is lost.
                let earlier = draftBeforeEdit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                text.wrappedValue = earlier.isEmpty ? body : earlier + "\n" + body
                draftBeforeEdit = nil
            }
            isSubmitting = false
        }
    }

    private func cancelEdit() {
        text.wrappedValue = draftBeforeEdit ?? ""
        draftBeforeEdit = nil
        onCancelEdit()
    }

    private func replyBanner(_ preview: ThreadChatReplyPreview) -> some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(.paeoniaOrnament)
                .frame(width: 3)
            ThreadChatReplyPreviewContent(preview: preview, snippetLineLimit: 1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .padding(.trailing, PaeoniaSpacing.space32)
        .fixedSize(horizontal: false, vertical: true)
        .paeoniaGlassEffect(.regular, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous))
        .overlay(alignment: .topTrailing) {
            ThreadChatBannerCloseButton(label: .dailyChatReplyCancel, action: onCancelReply)
        }
    }
}
