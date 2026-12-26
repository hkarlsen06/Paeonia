import Foundation
import Observation

/// The letter this person is writing, and its send. It is the only writer of the stored draft.
///
/// The draft is read from the phone once per account and couple, and memory is the source
/// after that, so a refresh never brings back a letter that was sent or thrown away. Until that
/// read works, which it can't while the phone is locked, no letter starts and nothing is
/// written, so a new letter never takes the place of one the composer doesn't know about. Every
/// change is written in the order it was made, through one chain of writes, and each write
/// carries the draft generation the draft was read in, so a late write never lands after a
/// privacy purge. Editing stops while a send runs.
@Observable
final class LetterComposer {
    private(set) var draft: LetterDraft?
    /// The picked photo, compressed once. Nil without a photo, or when its file was lost.
    private(set) var photo: Data?
    private(set) var isSending = false
    private(set) var isPreparingPhoto = false
    /// True after a set time that had passed was moved forward, until the author picks again.
    private(set) var movedPastTime = false
    /// The letter this composer last saw reach the server, by a send or in the sent list.
    private(set) var sentLetterID: UUID?
    /// That letter is hidden until after a goodbye, so no screen may open that shows its words.
    private(set) var sentIsHidden = false
    /// The last hidden letter it saw reach the server, until Us takes it to follow it.
    private(set) var sentGoodbye: GoodbyeLetter?
    /// Where the partner's evening is, for a hidden letter (`MailViewModel.partnerZoneID`).
    @ObservationIgnored var partnerZone: TimeZone?

    @ObservationIgnored private let cache: any MailCaching
    @ObservationIgnored private let gateway: (any MailGateway)?
    @ObservationIgnored private let operationProvider: any SyncClientOperationProviding
    /// Nil until the stored draft was read.
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var ownerUserID: UUID?
    /// The last read of the stored draft failed, as while the phone is locked.
    @ObservationIgnored private(set) var isUnread = false
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var lastWrite: Task<Bool, Never>?

    /// The account a draft was read for, and the draft generation it was read in.
    private struct Session: Equatable {
        let ownerUserID: UUID
        let generation: Int
        let load: Int
    }

    init(cache: any MailCaching, gateway: (any MailGateway)?, operationProvider: any SyncClientOperationProviding) {
        self.cache = cache
        self.gateway = gateway
        self.operationProvider = operationProvider
    }

    /// The draft has a photo that could not be read back, so Send stops until it is picked again or removed.
    var isPhotoMissing: Bool {
        draft?.content.photo != nil && photo == nil
    }

    /// Reads the stored draft of `ownerUserID`, after the writes still queued.
    func load(ownerUserID: UUID?) async {
        loads += 1
        let load = loads
        self.ownerUserID = ownerUserID
        session = nil
        draft = nil
        photo = nil
        movedPastTime = false
        sentGoodbye = nil
        isUnread = false
        guard let ownerUserID else { return }
        _ = await lastWrite?.value
        let stored = try? await cache.storedDraft(ownerUserID: ownerUserID)
        guard load == loads else { return }
        isUnread = stored == nil
        guard let stored else { return }
        session = Session(ownerUserID: ownerUserID, generation: stored.generation, load: load)
        draft = stored.draft
        photo = stored.photo
        // A hidden letter with nothing in it, left when the app closed on its page.
        if draft?.goodbye != nil, isDraftUntouched { discard() }
    }

    /// Reads the draft again when it could not be read, or when drafts were purged since it was
    /// read, as when the couple changed just before a leave purge ran.
    func reloadIfNeeded() async {
        if let session {
            guard await cache.draftGeneration != session.generation, self.session == session else { return }
        }
        guard let ownerUserID else { return }
        await load(ownerUserID: ownerUserID)
    }

    // MARK: Writing

    /// Starts a letter on `template`, or moves the one being written onto it. A note the
    /// author changed stays, otherwise the new card's first line replaces the old one. A time
    /// the author did not pick goes back to now, and the delivery step sets the new card's.
    /// False while a send runs, or before the stored draft was read.
    @discardableResult
    func choose(_ template: LetterTemplate) -> Bool {
        guard !isSending, session != nil else { return false }
        guard var current = draft else {
            startDraft(LetterDraft(content: LetterContent(templateKey: template.key, body: template.startingBody)))
            return true
        }
        let previous = LetterTemplate(current.content.templateKey)
        if current.content.trimmedBody.isEmpty || current.content.body == previous.startingBody {
            current.content.body = template.startingBody
        }
        current.content.templateKey = template.key
        current.awaitsCard = nil
        if !current.deliveryIsChosen { current.content.delivery = .now }
        change(current)
        return true
    }

    func updateBody(_ body: String) {
        guard !isSending, var current = draft else { return }
        current.content.body = LetterBody.limited(body)
        change(current)
    }

    func updateStep(_ step: LetterComposerStep) {
        guard !isSending, var current = draft, current.step != step else { return }
        current.step = step
        change(current)
    }

    func updateDelivery(_ delivery: LetterDelivery) {
        guard !isSending, var current = draft, current.goodbye == nil || delivery != .now else { return }
        current.content.delivery = delivery
        current.deliveryIsChosen = true
        movedPastTime = false
        change(current)
    }

    /// Compresses `data` and attaches it. Its bytes are written once, before the draft that
    /// names them. False when the photo cannot be read as an image.
    func pickPhoto(_ data: Data) async -> Bool {
        guard !isSending, draft != nil else { return false }
        isPreparingPhoto = true
        defer { isPreparingPhoto = false }
        guard let compressed = await Self.compress(data) else { return false }
        guard !Task.isCancelled, !isSending, var current = draft else { return false }
        let picked = LetterPhoto(
            id: UUID(),
            mimeType: compressed.mediaType,
            fileExtension: compressed.fileExtension,
            width: compressed.width,
            height: compressed.height
        )
        current.content.photo = picked
        current.content.storedPhotoID = nil
        enqueue { cache, owner, generation in
            await cache.saveDraftPhoto(compressed.data, id: picked.id, ownerUserID: owner, ifGeneration: generation)
        }
        photo = compressed.data
        change(current)
        return true
    }

    func removePhoto() {
        guard !isSending, var current = draft else { return }
        current.content.photo = nil
        current.content.storedPhotoID = nil
        photo = nil
        change(current)
    }

    func discard() {
        guard !isSending else { return }
        draft = nil
        photo = nil
        movedPastTime = false
        persist(nil)
    }

    /// A set time the author picked that has passed moves to an hour from now, and
    /// `movedPastTime` says so. True when it moved. A hidden letter moves to the next evening
    /// instead, whoever picked its time. A birthday time the author did not pick is left to
    /// `suggestDelivery`, or to Send, which sends it at once.
    @discardableResult
    func moveTimeIfPassed(now: Date = .now) -> Bool {
        guard !isSending, var current = draft, current.deliveryIsChosen || current.goodbye != nil,
              case let .at(date) = current.content.delivery, date <= now
        else { return false }
        if current.goodbye == nil {
            current.content.delivery = .at(now.addingTimeInterval(3_600))
        } else {
            current.content.delivery = current.unpickedDelivery(now: now, partnerZone: partnerZone)
            current.deliveryIsChosen = false
        }
        movedPastTime = true
        change(current)
        return true
    }

    /// Settles a draft whose pending send is one of `sent`, the letters the server has, as after
    /// the answer was lost or the app closed before it came. The draft is forgotten when that
    /// letter says what the draft says. Otherwise it stays (`settle`). `.ignored` when no
    /// pending send is in `sent`, and while a picked photo is still being prepared, so the
    /// draft is not forgotten just before the photo joins it.
    @discardableResult
    func forgetSent(_ sent: [Letter]) -> LetterSendOutcome {
        guard !isSending, !isPreparingPhoto, let current = draft, current.changing == nil,
              let pending = current.pendingSend, let letter = sent.first(where: { $0.id == pending.id })
        else { return .ignored }
        return settle(pending, with: letter)
    }

    // MARK: Sending

    /// Sends the letter being written to the couple `coupleID`. The send's letter id and
    /// operations reach the phone's storage before the request, so trying again, also after
    /// the app closed, sends the same letter and the server stores it once.
    func send(coupleID: UUID?, now: Date = .now) async -> LetterSendOutcome {
        guard !isSending, var current = draft, current.content.canSend else { return .ignored }
        if let passed = timePassed(now: now) { return .failed(passed) }
        guard let session, let coupleID, let gateway else { return .failed(.sendFailed) }
        if current.content.photo != nil, photo == nil { return .failed(.photoMissing) }
        let media = uploadMedia(for: current.content.photo)
        isSending = true
        defer { isSending = false }
        let isRetry = current.pendingSend != nil
        current.pendingSend = current.nextSend(partnerZone: partnerZone, makeOperation: operationProvider.makeOperation)
        draft = current
        guard await persist(current).value, let attempt = current.pendingSend else { return .failed(.sendFailed) }
        if current.changing != nil {
            return await sendChange(attempt, photo: media, coupleID: coupleID, gateway: gateway, session: session)
        }
        do {
            let letter = try await gateway.send(attempt, photo: media, coupleID: coupleID)
            guard self.session == session else { return .sent(letter) }
            return settle(attempt, isRetry: isRetry, with: letter)
        } catch {
            return .failed(MailError(sending: error, delivery: attempt.content.delivery.kind))
        }
    }

    /// Ends the send `attempt` now that the server has `letter` under its id. When the letter
    /// holds what the draft holds, the draft is forgotten. When an earlier try stored it without
    /// the author's later changes, the draft stays without its pending send, so the next Send
    /// makes a new letter and nothing the author wrote is lost. Only a retry can meet a letter
    /// an earlier try stored.
    ///
    /// No screen shows a hidden letter by itself, so its author would not notice a second one, or
    /// that it is gone. While it waits, the next save changes it. When it was unsent on another
    /// device, the draft stays as a new letter.
    private func settle(_ attempt: LetterSend, isRetry: Bool = true, with letter: Letter?) -> LetterSendOutcome {
        if letter == nil, draft?.goodbye != nil { return keepAsNewLetter(after: .changeLetterGone) }
        guard isRetry, let letter, draft?.isStored(as: letter) == false else {
            finishSend(attempt.id)
            return .sent(letter)
        }
        noteGoodbye(of: letter.id)
        if var current = draft {
            current.pendingSend = nil
            if current.goodbye != nil, letter.state == .sealed { current.changing = letter.id }
            change(current)
        }
        return .sentWithoutLastChanges(letter)
    }

    private func uploadMedia(for picked: LetterPhoto?) -> MemoryUploadMedia? {
        guard let picked, let photo else { return nil }
        return MemoryUploadMedia(
            data: photo, purpose: .letter, mimeType: picked.mimeType, fileExtension: picked.fileExtension,
            width: picked.width, height: picked.height
        )
    }

    /// `sentLetterID` names only a letter that the draft being written sent.
    private func startDraft(_ new: LetterDraft) {
        movedPastTime = false
        sentLetterID = nil
        change(new)
    }

    private func finishSend(_ letterID: UUID) {
        noteGoodbye(of: letterID)
        sentIsHidden = draft?.goodbye != nil
        draft = nil
        photo = nil
        movedPastTime = false
        sentLetterID = letterID
        persist(nil)
    }

    private func noteGoodbye(of letterID: UUID) {
        guard let goodbye = draft?.goodbye else { return }
        sentGoodbye = GoodbyeLetter(letterID: letterID, goodbye: goodbye)
    }

    // MARK: Storage

    /// Not private, because `LetterComposer+Goodbye` changes the draft too. Nothing else calls it.
    func change(_ updated: LetterDraft) {
        draft = updated
        persist(updated)
    }

    @discardableResult
    private func persist(_ draft: LetterDraft?) -> Task<Bool, Never> {
        enqueue { cache, owner, generation in
            await cache.saveDraft(draft, ownerUserID: owner, ifGeneration: generation)
        }
    }

    /// Runs `write` after every write queued before it. A write refused because drafts were
    /// purged since the draft was read makes the composer read the phone's draft again.
    @discardableResult
    private func enqueue(
        _ write: @escaping @Sendable (any MailCaching, UUID, Int) async -> Bool
    ) -> Task<Bool, Never> {
        guard let session else { return Task { false } }
        let previous = lastWrite
        let cache = cache
        let task = Task {
            _ = await previous?.value
            if await write(cache, session.ownerUserID, session.generation) { return true }
            if await cache.draftGeneration != session.generation, self.session == session {
                Task { await self.load(ownerUserID: session.ownerUserID) }
            }
            return false
        }
        lastWrite = task
        return task
    }

    /// Compressing a camera photo takes a moment, so it runs off the main actor.
    @concurrent
    private nonisolated static func compress(_ data: Data) async -> ImageCompressor.CompressedImage? {
        ImageCompressor.compress(data)
    }
}

// MARK: Defaults, the envelope, and changes to a sent letter

extension LetterComposer {
    /// Puts `occasion` on the envelope before the letter is written. Nil makes it an ordinary
    /// letter, whose arrival the author picks last. An envelope with something on it is kept
    /// from here on, before there is a card. An ordinary one holds nothing to keep.
    func pickEnvelope(_ occasion: LetterOccasion?) {
        guard !isSending else { return }
        guard var current = draft, current.awaitsCard != true else {
            pickFirstEnvelope(occasion)
            return
        }
        guard current.content.delivery.occasion != occasion else { return }
        current.content.delivery = occasion.map(LetterDelivery.openWhen) ?? .now
        current.deliveryIsChosen = occasion != nil
        movedPastTime = false
        change(current)
    }

    private func pickFirstEnvelope(_ occasion: LetterOccasion?) {
        guard let occasion, occasion.isWritten else {
            if draft != nil { discard() }
            return
        }
        guard session != nil else { return }
        var new = draft ?? LetterDraft(content: LetterContent(templateKey: .blank, body: ""))
        new.awaitsCard = true
        new.content.delivery = .openWhen(occasion)
        new.deliveryIsChosen = true
        if draft == nil {
            new.step = .envelope
            startDraft(new)
        } else {
            change(new)
        }
    }

    /// Sets when the letter arrives until the author picks it: a birthday card on the partner's
    /// next birthday morning when their birthday is saved, a hidden letter on the evening after
    /// the goodbye, and now otherwise. A birthday card waits for the partner's time zone before it
    /// moves.
    func suggestDelivery(partnerBirthday: String?, timeZone: TimeZone?, now: Date = .now) {
        guard !isSending, var current = draft, !current.deliveryIsChosen else { return }
        var suggested = current.unpickedDelivery(now: now, partnerZone: partnerZone)
        if current.goodbye == nil, current.content.templateKey == .birthday, let partnerBirthday {
            guard let timeZone else { return }
            suggested = LetterDelivery.birthdayMorning(partnerBirthday, in: timeZone, after: now) ?? .now
        }
        guard current.content.delivery != suggested else { return }
        current.content.delivery = suggested
        change(current)
    }

    /// Starts changing `letter`, which this person sent and which has not arrived. False while
    /// another letter is being written, which stays as it is, or before the stored draft was
    /// read. A change to the same letter goes on where it was. `goodbye` is the one a hidden
    /// letter waits for.
    func startChange(of letter: Letter, goodbye: LetterGoodbye? = nil) -> Bool {
        guard !isSending, session != nil else { return false }
        if let current = draft { return current.changing == letter.id }
        guard let changing = LetterDraft(changing: letter, goodbye: goodbye) else { return false }
        startDraft(changing)
        return true
    }

    /// Starts a hidden letter that arrives after `goodbye`, on an empty paper. False while another
    /// letter is being written, or before the stored draft was read.
    func hide(after goodbye: LetterGoodbye, now: Date = .now) -> Bool {
        guard !isSending, session != nil, draft == nil else { return false }
        var new = LetterDraft(content: LetterContent(templateKey: .missYou, body: ""))
        new.goodbye = goodbye
        new.content.delivery = new.unpickedDelivery(now: now, partnerZone: partnerZone)
        startDraft(new)
        return true
    }

    /// Puts the picture of `template` on the letter and leaves the words as they are.
    func updateCard(_ template: LetterTemplate) {
        guard !isSending, var current = draft else { return }
        current.content.templateKey = template.key
        change(current)
    }

    /// The visit moved, so a hidden letter now waits for `goodbye`.
    func setGoodbye(_ goodbye: LetterGoodbye, now: Date = .now) {
        guard !isSending, var current = draft, current.goodbye != nil else { return }
        current.setGoodbye(goodbye, now: now, partnerZone: partnerZone)
        movedPastTime = false
        change(current)
    }

    /// The hidden letter in `sentGoodbye`, once.
    func takeSentGoodbye() -> GoodbyeLetter? {
        defer { sentGoodbye = nil }
        return sentGoodbye
    }

    /// Settles a change from `sent`, the letters the server has. A change the letter already
    /// holds, as after a save whose answer was lost, is done. A change that was never sent, to a
    /// letter that arrived, stays as a new letter. A sent change to a letter that arrived without
    /// it is left to its next save, whose answer says whether it landed first.
    func settleChange(_ sent: [Letter], now: Date = .now) -> LetterSendOutcome {
        guard !isSending, !isPreparingPhoto, let current = draft, let letterID = current.changing,
              let letter = sent.first(where: { $0.id == letterID })
        else { return .ignored }
        if current.landed(in: letter, now: now) {
            finishSend(letterID)
            return .sent(letter)
        }
        guard current.pendingSend == nil, letter.state != .sealed else { return .ignored }
        return keepAsNewLetter(after: .changeTooLate)
    }

    /// Ends the change to `letter` once its author unsent it. A change with nothing new goes, and
    /// one with new words or a new photo stays as a new letter.
    func endChange(of letter: Letter) {
        guard !isSending, let current = draft, current.changing == letter.id else { return }
        if LetterDraft(changing: letter)?.content == current.content {
            discard()
        } else {
            keepAsNewLetter()
        }
    }

    /// Puts `photoID`, the photo the letter has now, in place of a kept photo another phone
    /// replaced or removed since the change started. Nil leaves the change without a photo.
    func keepLetterPhoto(_ photoID: UUID?) {
        guard !isSending, var current = draft, current.changing != nil, current.content.photo == nil else { return }
        current.content.storedPhotoID = photoID
        change(current)
    }

    /// The reason Send stops when the time has passed, after moving it: a picked time moves an
    /// hour ahead, and a birthday time a default set now goes at once, which the author confirms
    /// by sending again.
    private func timePassed(now: Date) -> MailError? {
        if moveTimeIfPassed(now: now) { return .timePassed }
        guard var current = draft, !current.deliveryIsChosen, case let .at(date) = current.content.delivery,
              date <= now
        else { return nil }
        current.content.delivery = .now
        current.deliveryIsChosen = true
        change(current)
        return .birthdayPassed
    }

    /// Saves the change `attempt` to a letter that has not arrived. The answer, also a replay's,
    /// says the change landed, whatever the letter says now. A letter that arrived or was unsent
    /// first leaves the draft as a new letter.
    private func sendChange(
        _ attempt: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID, gateway: any MailGateway, session: Session
    ) async -> LetterSendOutcome {
        do {
            let letter = try await gateway.change(attempt, photo: photo, coupleID: coupleID)
            guard self.session == session else { return .sent(letter) }
            return settle(attempt, isRetry: false, with: letter)
        } catch {
            let failure = MailError(changing: error, delivery: attempt.content.delivery.kind)
            guard self.session == session else { return .failed(failure) }
            return settleFailedChange(failure)
        }
    }

    /// A refusal because the letter arrived or was unsent leaves the change as a new letter. A
    /// save that may have landed is marked so, and keeps its operation, so saving again is a
    /// replay that the server stores once.
    private func settleFailedChange(_ failure: MailError) -> LetterSendOutcome {
        switch failure {
        case .changeTooLate, .changeLetterGone:
            return keepAsNewLetter(after: failure)
        case .changeUnconfirmed, .changeUnconfirmedOffline:
            if var current = draft, !current.unconfirmed {
                current.unconfirmed = true
                change(current)
            }
            return .failed(failure)
        case .changePhotoChanged where draft?.content.storedPhotoID == nil:
            return .failed(.changeFailed)
        default:
            return .failed(failure)
        }
    }

    private func keepAsNewLetter(after failure: MailError) -> LetterSendOutcome {
        .notChanged(keepAsNewLetter() ? failure.withPhotoLeftBehind : failure)
    }

    /// Turns a change that could not be saved into a new letter with the same card, note, new
    /// photo and time. A photo the old letter kept on the server stays with that letter. True
    /// when the change kept such a photo.
    @discardableResult
    private func keepAsNewLetter() -> Bool {
        guard var current = draft else { return false }
        let leftPhoto = current.content.storedPhotoID != nil
        current.changing = nil
        current.pendingSend = nil
        current.content.storedPhotoID = nil
        current.keepsMeeting = false
        current.unconfirmed = false
        change(current)
        return leftPhoto
    }
}
