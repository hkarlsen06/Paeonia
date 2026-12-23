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
