import PhotosUI
import SwiftUI

/// Where a letter for the first evening apart is written and hidden, all on one page: the paper with
/// its pictures, one line that says when it arrives, and one button. Every change is kept on the
/// phone, so closing it or a failed try loses nothing.
struct HiddenLetterPage: View {
    let mail: MailViewModel
    let partnerName: String
    let onClose: () -> Void
    /// The letter is hidden, and its author saw the envelope closed.
    let onHidden: () -> Void

    @State private var isPickingTime = false
    @State private var isPickingPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var photo = ImageLoad<UUID>.loading
    @State private var isConfirmingDiscard = false
    @State private var paperFrame = CGRect.zero
    @State private var sealing: Sealing?
    /// The page is on its way out, so a draft that goes with it means nothing more.
    @State private var isClosing = false
    /// What the days on the page are counted from.
    @State private var now = Date()
    @Environment(VisitsViewModel.self) private var visits: VisitsViewModel?
    @Environment(\.attachmentImageProvider) private var attachmentImageProvider
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @FocusState private var isWriting: Bool

    /// The draft is gone once the letter is saved, so the envelope keeps what it holds.
    private struct Sealing {
        var letter: HiddenLetter
        let photo: UIImage?
        let page: CGRect
        var stage = HiddenLetterSealing.Stage.onPage
        var isWaiting = false
        var hasFailed = false
        var hidesPage = true
    }

    private var composer: LetterComposer { mail.composer }
    private var letter: HiddenLetter { HiddenLetter(composer) }
    private var isChange: Bool { composer.draft?.changing != nil }
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var hidesPage: Bool { sealing?.hidesPage == true }

    var body: some View {
        page
            .allowsHitTesting(sealing == nil)
            .background { PaeoniaGlowBackground() }
            .overlay {
                if let sealing {
                    HiddenLetterSealing(
                        letter: sealing.letter, photo: sealing.photo, page: sealing.page, stage: sealing.stage,
                        isWaiting: sealing.isWaiting
                    )
                    .transition(.identity)
                }
            }
            .navigationTitle(Text(.mailReaderTo(partnerName)))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar { bar }
            .interactiveDismissDisabled(sealing != nil || hasChanges)
            .partnerOverlayRegion(.writing, isActive: isWriting)
            .photosPicker(isPresented: $isPickingPhoto, selection: $pickedPhoto, matching: .images)
            .task(id: pickedPhoto) { await attachPickedPhoto() }
            .task(id: photoID) { await loadPhoto() }
            .task { await mail.loadDeliveryOptions() }
            .onAppear(perform: open)
            .onCalendarDayChange(perform: bringUpToDate)
            .onDisappear(perform: tidyUp)
            .onChange(of: visits?.state) { followVisits() }
            .onChange(of: isWriting) { _, isWriting in
                if isWriting { isPickingTime = false }
            }
            .onChange(of: isPickingTime) { _, isPicking in
                if isPicking { PaeoniaKeyboard.dismiss() }
            }
            // An earlier try turned out to have saved it, or the couple changed.
            .onChange(of: composer.draft == nil) { _, isGone in
                if isGone, sealing == nil, !isClosing { onHidden() }
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isPickingTime)
            .alert(Text(.mailComposerDiscardChangesTitle), isPresented: $isConfirmingDiscard) {
                Button(role: .cancel) {} label: { Text(.commonCancel) }
                Button(role: .destructive) {
                    leave()
                    composer.discard()
                } label: {
                    Text(.mailComposerDiscardChanges)
                }
            } message: {
                Text(
                    composer.draft?.unconfirmed == true
                        ? .mailComposerDiscardChangesMaybeSavedMessage : .mailComposerDiscardChangesMessage
                )
            }
    }

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        if sealing == nil {
            ToolbarItem(placement: .topBarLeading) {
                PaeoniaToolbarClose(action: close)
                    .accessibilityIdentifier("mail.hide.close")
            }
        }
        ToolbarItem(placement: .principal) {
            if sealing == nil, !isAccessibilitySize {
                title.lineLimit(1)
            } else {
                // Without an item here the system puts the title in the bar in its own small type.
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
    }

    private var title: some View {
        Text(.mailReaderTo(partnerName))
            .font(PaeoniaTypography.collectionHeroTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    /// The largest text needs more than one screen, so there the page scrolls and the button follows it.
    @ViewBuilder
    private var page: some View {
        if isAccessibilitySize {
            PaeoniaReadableScroll(maxWidth: PaeoniaSpacing.focusedContentWidth) {
                VStack(spacing: PaeoniaSpacing.space24) {
                    title
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(hidesPage ? 0 : 1)
                    paper.frame(minHeight: 340)
                    time.opacity(hidesPage ? 0 : 1)
                    hideButton
                }
                .padding(.bottom, PaeoniaSpacing.space24)
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneBar(isFocused: isWriting)
        } else {
            VStack(spacing: PaeoniaSpacing.space16) {
                paper
                    .frame(minHeight: 120, maxHeight: isPickingTime ? 230 : 430)
                    .layoutPriority(1)
                time.opacity(hidesPage ? 0 : 1)
                Spacer(minLength: 0)
            }
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.top, PaeoniaSpacing.space8)
            .paeoniaBottomBar {
                hideButton
                    .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                    .contentMargins(for: .container, edges: .horizontal)
                    .padding(.vertical, PaeoniaSpacing.space12)
            }
            .keyboardDoneBar(isFocused: isWriting)
        }
    }

    private var paper: some View {
        HiddenLetterSheet {
            LetterEditor(
                text: Binding(get: { composer.draft?.content.body ?? "" }, set: { composer.updateBody($0) }),
                partnerName: partnerName, identifier: "mail.hide.words", isFocused: $isWriting
            )
            // In the largest text the page scrolls, and it follows the cursor only when the paper doesn't scroll too.
            .scrollDisabled(isAccessibilitySize)
        } pictures: {
            photoButton
            Spacer(minLength: 0)
            charactersLeft
            Spacer(minLength: 0)
            cardButton
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { paperFrame = $0 }
        // Its copy lies in the same place, so nothing fades while one takes over from the other.
        .opacity(hidesPage ? 0 : 1)
        .animation(nil, value: hidesPage)
    }

    @ViewBuilder
    private var time: some View {
        if let goodbye = composer.draft?.goodbye, let arrives = letter.arrives {
            HiddenLetterTime(
                arrives: arrives, partnerZone: letter.partnerZone, partnerName: partnerName,
                range: goodbye.pickable(now: now, arrival: arrives), now: now, isPicking: $isPickingTime,
                onPick: { composer.updateDelivery(.at($0)) }
            )
        }
    }

    private var hideButton: some View {
        Button(action: hide) {
            Text(isChange ? .mailComposerSaveChanges : .goodbyeHideAction)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .disabled(!canHide)
        .opacity(hidesPage ? 0 : 1)
        .accessibilityIdentifier("mail.hide.action")
    }

    private var canHide: Bool {
        composer.draft?.content.canSend == true && !composer.isSending && !isPreparingPhoto
    }

    @ViewBuilder
    private var charactersLeft: some View {
        let used = LetterBody.length(composer.draft?.content.body ?? "")
        if used > LetterBody.maxLength - 200 {
            Text(.commonCharactersLeft(LetterBody.maxLength - used))
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaPaperInkSecondary)
        }
    }
}

// MARK: The pictures on the paper

private extension HiddenLetterPage {
    /// The photo the letter has, picked here or already on the server.
    var photoID: UUID? {
        composer.draft.flatMap { $0.content.photo?.id ?? $0.content.storedPhotoID }
    }

    var shownPhoto: UIImage? { photoID.flatMap(photo.image(for:)) }

    var isPreparingPhoto: Bool { composer.isPreparingPhoto || pickedPhoto != nil }

    @ViewBuilder
    var photoButton: some View {
        if photoID == nil, !isPreparingPhoto {
            Button { isPickingPhoto = true } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 22))
                    .foregroundStyle(.paeoniaPaperHint)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityLabel(Text(.mailComposerPhotoChoose))
            .accessibilityIdentifier("mail.hide.photo")
        } else {
            let hasFailed = photoID.map { photo.hasFailed(for: $0) } ?? false
            Menu {
                Button { isPickingPhoto = true } label: {
                    Label { Text(.mailComposerPhotoChange) } icon: { Image(systemName: "photo") }
                }
                Button(role: .destructive, action: composer.removePhoto) {
                    Label { Text(.mailComposerPhotoRemove) } icon: { Image(systemName: "trash") }
                }
            } label: {
                HiddenLetterPhoto(image: isPreparingPhoto ? nil : shownPhoto, isLoading: !hasFailed)
            }
            .disabled(isPreparingPhoto)
            .accessibilityLabel(Text(.mailReaderPhoto))
            .accessibilityIdentifier("mail.hide.photo")
        }
    }

    /// Each tap puts the next card on the letter.
    var cardButton: some View {
        let card = letter.card
        return Button {
            guard let index = LetterTemplate.all.firstIndex(where: { $0.key == card }) else { return }
            PaeoniaHaptics.selection()
            composer.updateCard(LetterTemplate.all[(index + 1) % LetterTemplate.all.count])
        } label: {
            ZStack {
                HiddenLetterCard(card: card)
                    .id(card)
                    .transition(.paeoniaPop)
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: card)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityLabel(Text(LetterTemplate(card).name))
        .accessibilityHint(Text(.mailComposerTemplateTitle))
        .accessibilityIdentifier("mail.hide.card")
    }

    func attachPickedPhoto() async {
        guard let pickedPhoto else { return }
        let data = try? await pickedPhoto.loadTransferable(type: Data.self)
        guard !Task.isCancelled else { return }
        await mail.pickPhoto(data)
        if self.pickedPhoto == pickedPhoto { self.pickedPhoto = nil }
    }

    func loadPhoto() async {
        guard let photoID, photo.image(for: photoID) == nil else { return }
        photo = .loading
        var data = composer.draft?.content.photo == nil ? nil : composer.photo
        if data == nil, let letterID = composer.draft?.changing, photoID == composer.draft?.content.storedPhotoID {
            let context = MediaReadContext(
                .letter, parentID: letterID, authorID: try? PaeoniaEncryption.shared.requireIdentity().userID
            )
            data = await (attachmentImageProvider ?? MemoryMediaImageService.shared)?
                .imageData(for: photoID, context: context)
        }
        let image: UIImage? = if let data {
            await MemoryImageDecoding.downsample(data, maxPixelSize: Self.photoPixels)
        } else {
            nil
        }
        guard !Task.isCancelled else { return }
        photo = ImageLoad(image, for: photoID)
    }

    /// Enough for the small print on the densest screen.
    static let photoPixels = 400
}

// MARK: Opening and closing

private extension HiddenLetterPage {
    func open() {
        bringUpToDate()
        if composer.draft?.content.body.isEmpty == true { isWriting = true }
    }

    /// Also when a new day starts, or the app comes back, with the page open.
    func bringUpToDate() {
        now = .now
        followVisits()
        mail.suggestDelivery()
        composer.moveTimeIfPassed()
    }

    func followVisits() {
        guard let visits, visits.hasLoaded else { return }
        composer.followVisits(visits.state)
    }

    /// The page says something else than the letter that is already hidden, or a save of it that got
    /// no answer may have landed.
    var hasChanges: Bool {
        guard let draft = composer.draft, let changing = draft.changing else { return false }
        return draft.unconfirmed || mail.letter(id: changing).map(composer.changes) ?? true
    }

    /// A new letter stays on the phone. Changes to a hidden one are thrown away only when the author
    /// says so.
    func close() {
        PaeoniaKeyboard.dismiss()
        if hasChanges {
            isConfirmingDiscard = true
        } else {
            leave()
        }
    }

    func leave() {
        isClosing = true
        onClose()
    }

    /// Keeps no empty letter, and no change that changes nothing.
    func tidyUp() {
        guard composer.draft?.goodbye != nil else { return }
        if composer.isDraftUntouched || (isChange && !hasChanges) { composer.discard() }
    }
}

// MARK: Hiding

private extension HiddenLetterPage {
    func hide() {
        guard canHide else { return }
        PaeoniaKeyboard.dismiss()
        Task { await seal() }
    }

    /// The sheet goes into the envelope while the letter is saved, and the envelope closes once it is.
    /// Without a sound, because the partner may sit in the same room.
    func seal() async {
        mail.isSealingLetter = true
        defer { mail.isSealingLetter = false }
        withAnimation(PaeoniaMotion.stateChange) {
            sealing = Sealing(letter: letter, photo: shownPhoto, page: paperFrame)
        }
        let saving = Task {
            await mail.send()
            sealing?.hasFailed = composer.draft != nil
        }
        if !reduceMotion {
            // The envelope has to be on the page before it can move.
            try? await Task.sleep(for: .milliseconds(30))
            move(to: .overEnvelope, PaeoniaMotion.pairedScreenTransition)
            try? await Task.sleep(for: .seconds(0.62))
            if sealing?.hasFailed == true { return await putBack() }
            move(to: .inside, PaeoniaMotion.standardCurve(duration: 0.4))
        }
        let slow = Task {
            try await Task.sleep(for: .seconds(0.6))
            withAnimation(PaeoniaMotion.stateChange) { sealing?.isWaiting = true }
        }
        if !reduceMotion { try? await Task.sleep(for: .seconds(0.42)) }
        await saving.value
        slow.cancel()
        guard composer.draft == nil, let hidden = composer.sentLetterID else { return await putBack() }
        // The server may have kept the time of an earlier try.
        if let arrives = mail.letter(id: hidden)?.deliverAt { sealing?.letter.arrives = arrives }
        withAnimation(PaeoniaMotion.stateChange) { sealing?.isWaiting = false }
        if !reduceMotion {
            move(to: .closed, PaeoniaMotion.envelopeClose)
            try? await Task.sleep(for: .seconds(0.55))
        }
        move(to: .sealed, reduceMotion ? PaeoniaMotion.stateChange : .spring(duration: 0.4, bounce: 0.35))
        PaeoniaHaptics.sealPressed()
        await say(sealing?.letter)
        onHidden()
    }

    private func move(to stage: HiddenLetterSealing.Stage, _ animation: Animation) {
        withAnimation(animation) { sealing?.stage = stage }
    }

    /// The letter wasn't saved, and a banner says why. The sheet comes back as it was.
    private func putBack() async {
        withAnimation(PaeoniaMotion.stateChange) { sealing?.isWaiting = false }
        if !reduceMotion {
            move(to: .onPage, PaeoniaMotion.heroMorph)
            try? await Task.sleep(for: .seconds(0.5))
        }
        withAnimation(PaeoniaMotion.stateChange) { sealing?.hidesPage = false }
        try? await Task.sleep(for: PaeoniaMotion.stateChangeSettled)
        sealing = nil
        // Meanwhile the live feed may have shown that it was saved after all, or that the visit moved.
        if composer.draft == nil { onHidden() } else { followVisits() }
    }

    /// Long enough to read, and for VoiceOver to say.
    private func say(_ letter: HiddenLetter?) async {
        if let letter, let arrives = letter.arrives {
            let day = arrives.goodbyeDayName(in: letter.partnerZone ?? .current)
            var announcement = AttributedString(String(localized: .goodbyeHideSealed(day)))
            announcement.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(announcement).post()
        }
        try? await Task.sleep(for: .seconds(usesVoiceOver ? 2.6 : 1.2))
    }
}
