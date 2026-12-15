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
