import Foundation

/// Edits stay in the sheet until it closes. Cancel keeps the original invite,
/// even when a replacement has the same visible code.
struct PairingCodeInput {
    private let saved: PendingJoinInvite?
    private(set) var code: String
    private(set) var invite: PendingJoinInvite?
    private(set) var error: LocalizedStringResource?

    init(saved: PendingJoinInvite? = nil, recovering: Bool = false) {
        self.saved = saved
        code = saved?.code ?? ""
        invite = saved
        if recovering { error = .pairingJoinErrorPrivateInvite }
    }

    mutating func edit(_ input: String) -> Bool {
        // The keyboard may write the current value back on first focus.
        // That neither edits a saved link nor dismisses the recovery hint.
        guard input != code else { return true }
        error = nil
        let replacement: PendingJoinInvite?
        do {
            replacement = try PendingJoinInvite.pasted(in: input)
        } catch {
            self.error = .pairingJoinErrorPrivateInvite
            return false
        }
        if let replacement {
            discardEdits()
            code = replacement.code
            invite = replacement
        } else {
            guard let text = PairingInviteCode.typedText(input) else {
                error = .pairingCodeEntryInvalid
                return false
            }
            discardEdits()
            code = text
            invite = PendingJoinInvite(code: text)
        }
        return true
    }

    func discardEdits() {
        if invite?.reference != saved?.reference { invite?.discard() }
    }
}

/// The check receives only the code. A link's local reference follows it on acceptance.
struct PairingCodeSubmission {
    /// Asks whether the code works before the sheet takes it. On `false` the cells shake
    /// and the sheet stays open with the keyboard up, so the user can fix the code. The
    /// check says why through the banner. Nil takes every code.
    var check: ((String) async -> Bool)?
    /// Keeps the code. The sheet calls it once it has closed. A caller that moves to
    /// another screen here takes the sheet with it, so any earlier would cut off the lit
    /// cells or the sheet sliding away.
    let accept: (PendingJoinInvite) -> Void

    func submitLink(_ invite: PendingJoinInvite) async {
        if await check?(invite.code) ?? true {
            accept(invite)
        } else {
            invite.discard()
        }
    }
}

/// Where the code in `PairingCodeEntrySheet` stands. Its cells draw each state.
enum PairingCodeEntryState: Equatable {
    case editing
    /// The submission's check is running.
    case checking
    /// The sheet took the code. The cells light up one after another before it closes.
    case accepted
    /// The check turned the code down. The cells stay marked until the next edit.
    case refused

    /// The code can't change while it is checked or after the sheet took it.
    var locksCode: Bool {
        self == .checking || self == .accepted
    }
}
