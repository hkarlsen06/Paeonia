/// What came of tapping Send.
enum LetterSendOutcome: Equatable {
    /// The server has the letter. Nil when its author deleted it before a retry arrived.
    case sent(Letter?)
    /// The server has the letter from an earlier try whose answer was lost, so it lacks what
    /// the author changed since. The draft stays as a new letter with those changes, or as a
    /// change to that letter while it is hidden, and the author is told.
    case sentWithoutLastChanges(Letter)
    /// The letter being changed had arrived or been unsent, so the change was not saved. The
    /// draft stays as a new letter with everything the author wrote, and the author is told.
    case notChanged(MailError)
    case failed(MailError)
    /// Nothing to send, or a send is already running.
    case ignored
}
