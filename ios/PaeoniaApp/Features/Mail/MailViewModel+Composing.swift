import Foundation

/// What the composer asks Mail while a letter is being written.
extension MailViewModel {
    /// True while the composer changes a letter that waits for the next meeting. Keeping that
    /// choice needs no new check, since only a move to the next meeting is checked (`edit_letter`).
    var keepsMeeting: Bool {
        guard let draft = composer.draft else { return false }
        return draft.changing != nil && draft.keepsMeeting
    }

    /// True while an "Open when" letter can't be sent because no app the partner uses knows them.
    /// A letter that already waits for its moment can still be changed.
    var partnerNeedsUpdate: Bool {
        guard let deliveryOptions, deliveryOptions.takesOpenWhen != true else { return false }
        return composer.draft?.changing.flatMap(letter(id:))?.isForLater != true
    }

    /// Starts a birthday card on the partner's next birthday morning, and a hidden letter on the
    /// evening after the goodbye, until the author picks a time. Without the options nothing is
    /// known about the birthday, so its time stays.
    func suggestDelivery(now: Date = .now) {
        guard deliveryOptions != nil || composer.draft?.goodbye != nil else { return }
        composer.suggestDelivery(
            partnerBirthday: deliveryOptions?.partnerBirthday,
            timeZone: deliveryOptions?.partnerTimeZoneID.flatMap(TimeZone.init(identifier:)),
            now: now
        )
    }

    /// Gives the composer the remembered zone while the last read said that the partner shares their
    /// location, whichever of the two came last, and moves a hidden letter's suggested evening with it.
    func followPartnerZone() {
        let isShared = deliveryOptionsFailure == nil && deliveryOptions?.partnerTimeZoneID != nil
        composer.partnerZone = isShared ? partnerZoneID.flatMap(TimeZone.init(identifier:)) : nil
        if composer.draft?.goodbye != nil { suggestDelivery() }
    }

    /// Opens the page where a letter for after `goodbye` is written and hidden, on the one already
    /// being written if there is one. An ordinary letter with nothing in it gives way. False when
    /// there is something in it, so the person is asked before it opens.
    func hideLetter(after goodbye: LetterGoodbye, now: Date = .now) async -> Bool {
        await composer.reloadIfNeeded()
        if composer.isDraftUntouched { composer.discard() }
        if let draft = composer.draft, draft.goodbye == nil || draft.changing != nil { return false }
        guard composer.draft != nil || composer.hide(after: goodbye, now: now) else {
            post(.openFailed)
            return true
        }
        isHidingLetter = true
        return true
    }

    /// Closes that page for something else. The letter stays in its draft. True when it was open.
    func closeHidingPage() -> Bool {
        defer { isHidingLetter = false }
        return isHidingLetter
    }

    /// The person or the couple changed, so nothing of Mail stays open.
    func closeScreens() {
        presentation = nil
        isHidingLetter = false
    }

    /// Opens the letter being written, or a new one.
    func openDraft() {
        if composer.draft?.goodbye != nil {
            isHidingLetter = true
        } else {
            present(MailPresentation(path: [.composer], tab: .sent))
        }
    }

    /// Settles an earlier try to send whose answer was lost, from `sent`, the letters the server has.
    /// An ordinary letter that turns out to be there shows in Sent. A hidden one shows nowhere, so its
    /// author is told. `changedBefore` is the letter being changed, as it was before this read.
    func settle(_ sent: [Letter], changedBefore: Letter?) {
        if let changed = composer.draft?.changing.flatMap(letter(id:)) {
            composer.followMove(of: changed, from: changedBefore)
        }
        let asked = composer.draft?.content.delivery
        let outcome = composer.draft?.changing == nil ? composer.forgetSent(sent) : composer.settleChange(sent)
        switch outcome {
        case let .sent(letter) where composer.sentIsHidden:
            post(hidOldTime(letter, asked: asked) ? .oldTimeSaved : .savedAfterAll)
        case let .sentWithoutLastChanges(letter): post(lastChangesMissing(from: letter))
        case let .notChanged(error): post(error)
        case .sent, .failed, .ignored: break
        }
    }

    /// What to tell the author when `letter` was stored by an earlier try, without what they changed
    /// since. The composer goes on with a change to it, or with a new letter.
    func lastChangesMissing(from letter: Letter) -> MailError {
        composer.draft?.changing == letter.id ? .changesNotAddedYet : .changesNotAdded
    }

    /// The letter that was just hidden is there from an earlier try, with another time than `asked`,
    /// the one the page showed. No screen shows its time on its own, so the author must be told. An
    /// ordinary letter shows its time in Sent, where the author lands.
    func hidOldTime(_ letter: Letter?, asked: LetterDelivery?) -> Bool {
        guard composer.sentIsHidden, let letter, let asked else { return false }
        return !letter.arrives(as: asked)
    }

    /// Starts a letter on `template` when the stored one could not be read before. False when
    /// there turns out to be one, which the composer goes on with, or when it still can't be
    /// read, and the person is told.
    func readDraft(thenChoose template: LetterTemplate) async -> Bool {
        await composer.reloadIfNeeded()
        if composer.isUnread {
            post(.openFailed)
            return false
        }
        guard composer.draft == nil || composer.draft?.awaitsCard == true else { return false }
        return composer.choose(template)
    }

    /// Attaches a photo the picker loaded, or tells the person it could not be read.
    func pickPhoto(_ data: Data?) async {
        guard let data, await composer.pickPhoto(data) else {
            guard !Task.isCancelled else { return }
            post(.photoUnreadable)
            return
        }
    }
}
