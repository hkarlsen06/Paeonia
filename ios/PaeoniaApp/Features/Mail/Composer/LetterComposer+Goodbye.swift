import Foundation

/// A hidden letter that is still being written.
extension LetterComposer {
    /// Gives the hidden letter the goodbye as `visits` put it now. Nothing changes while a send runs.
    func followVisits(_ visits: CoupleVisits, now: Date = .now) {
        guard !isSending, let goodbye = draft?.goodbye,
              let current = visits.renewed(goodbye, today: LockScreenCalendarDate(containing: now, in: .current))
        else { return }
        setGoodbye(current, now: now)
    }

    /// The server moved `letter`, the hidden letter being changed, to after a visit that got longer.
    /// The page then shows that time, unless its author has picked another, so saving never brings the
    /// letter forward by itself. `before` is the letter as this phone last showed it.
    func followMove(of letter: Letter, from before: Letter?) {
        guard !isSending, var current = draft, current.goodbye != nil, current.changing == letter.id,
              case let .at(shown) = current.content.delivery, let moved = letter.deliverAt,
              let earlier = before?.deliverAt ?? letter.askedDeliverAt, abs(shown.timeIntervalSince(earlier)) < 1,
              moved > shown
        else { return }
        current.move(from: shown, to: moved)
        change(current)
    }

    /// The letter holds nothing its author wrote or picked, only its card, so another letter may
    /// take its place. A time picked for an empty hidden letter is nothing to keep.
    var isDraftUntouched: Bool {
        guard let draft, draft.changing == nil, draft.pendingSend == nil, draft.content.photo == nil, !isPreparingPhoto
        else { return false }
        if draft.goodbye != nil { return draft.content.trimmedBody.isEmpty }
        return !draft.deliveryIsChosen && (draft.content.trimmedBody.isEmpty
            || draft.content.body == LetterTemplate(draft.content.templateKey).startingBody)
    }

    /// The hidden letter is a change to one already sent, and holds something `letter`, as the server
    /// has it, doesn't. A time the visit moved counts, because the page shows it and the letter may
    /// not have it yet.
    func changes(_ letter: Letter) -> Bool {
        guard let draft, draft.changing == letter.id, let before = LetterDraft(changing: letter)?.content else {
            return false
        }
        return draft.content != before
    }
}
