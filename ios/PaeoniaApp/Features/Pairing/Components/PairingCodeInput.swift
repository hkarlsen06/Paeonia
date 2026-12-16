import SwiftUI

/// Edits stay in the sheet until it closes. Cancel keeps the original invite,
/// even when a replacement has the same visible code.
struct PairingCodeInput {
    private enum Draft {
        case typing(String)
        case captured(PendingJoinInvite, text: String)
    }

    private let saved: PendingJoinInvite?
    private let capture: @MainActor (String) throws -> PendingJoinInvite
    private let discard: @MainActor (PendingJoinInvite) -> Void
    private var draft: Draft
    private(set) var error: LocalizedStringResource?

    init(
        saved: PendingJoinInvite? = nil,
        recovering: Bool = false,
        capture: @escaping @MainActor (String) throws -> PendingJoinInvite = PendingJoinInvite.typed,
        discard: @escaping @MainActor (PendingJoinInvite) -> Void = { $0.discard() },
        reveal: @MainActor (UUID) -> String? = PrivatePairingInvites.typedEntry
    ) {
        self.saved = saved
        self.capture = capture
        self.discard = discard
        draft = saved.map { invite in
            // A saved typed code reopens with both groups, so a typo stays fixable.
            guard let full = invite.reference.flatMap(reveal), full.hasPrefix(invite.code) else {
                return .captured(invite, text: invite.code)
            }
            return .captured(invite, text: full)
        } ?? .typing("")
        if recovering { error = .pairingJoinErrorPrivateInvite }
    }

    /// Only the editor can see the second group. The check gets the public lookup
    /// and the join screen keeps a local reference to the complete invitation.
    var code: String {
        switch draft {
        case let .typing(text), let .captured(_, text): text
        }
    }

    var invite: PendingJoinInvite? {
        switch draft {
        case let .typing(text): PendingJoinInvite(code: text)
        case let .captured(value, _): value
        }
    }

    var submittableInvite: PendingJoinInvite? { error == nil ? invite : nil }

    /// A whole private code or a pasted link. The first row alone can also be an
    /// older code, so it never counts as complete.
    var completeInvite: PendingJoinInvite? {
        guard saved == nil, case .captured = draft else { return nil }
        return submittableInvite
    }

    mutating func edit(_ input: String) -> Bool {
        replace(input, pastedItems: 0)
    }

    mutating func paste(_ items: [String]) -> Bool {
        guard !items.isEmpty else {
            error = .pairingCodeEntryInvalid
            return false
        }
        return replace(items.joined(separator: " "), pastedItems: items.count)
    }

    private mutating func replace(_ input: String, pastedItems: Int) -> Bool {
        // The keyboard may write the current value back on first focus.
        // That neither edits a saved link nor dismisses the recovery hint.
        guard pastedItems > 0 || input != code else { return true }
        error = nil
        do {
            if let link = try PendingJoinInvite.pasted(in: input) {
                discardEdits()
                draft = .captured(link, text: link.code)
                return true
            }
            // A shared message can contain an App Store link. Two separate codes
            // on the clipboard must never combine into one private invitation.
            guard pastedItems < 2, let text = PairingInviteCode.entryCharacters(input),
                  pastedItems == 0 || [PairingInviteCode.length, PairingInviteCode.privateLength].contains(text.count)
            else {
                error = .pairingCodeEntryInvalid
                return false
            }
            guard text != code else { return true }
            let next: Draft
            if text.count == PairingInviteCode.privateLength {
                next = .captured(try capture(text), text: text)
            } else {
                next = .typing(text)
            }
            discardEdits()
            draft = next
            return true
        } catch {
            self.error = .pairingJoinErrorPrivateInvite
            return false
        }
    }

    func discardEdits() {
        if let invite, let reference = invite.reference, reference != saved?.reference { discard(invite) }
    }
}

/// The check receives only the code. A link's local reference follows it on acceptance.
struct PairingCodeSubmission {
    /// Asks whether the code works before the sheet takes it. On `false` the cells shake
    /// and the sheet stays open with the keyboard up, so the user can fix the code. The
    /// check says why through the banner. Nil takes every code.
    var check: ((PendingJoinInvite) async -> Bool)?
    /// Keeps the code. The sheet calls it once it has closed. A caller that moves to
    /// another screen here takes the sheet with it, so any earlier would cut off the lit
    /// cells or the sheet sliding away.
    let accept: (PendingJoinInvite) -> Void

    func submitLink(_ invite: PendingJoinInvite) async {
        if await check?(invite) ?? true {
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

struct PairingCodeEditor: View {
    @Binding var code: String
    @FocusState.Binding var fieldFocused: Bool
    let changingSaved: Bool
    let state: PairingCodeEntryState
    /// Lights the typed characters before Continue confirms them.
    let isComplete: Bool
    let waves: Int
    let refusals: Int
    let showShortHint: Bool
    let submit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if changingSaved {
            // Keep the insertion point so someone can fix a character in a saved code.
            field
                .font(.title2.monospaced())
                .multilineTextAlignment(.center)
                .padding(PaeoniaSpacing.space16)
                .background(.paeoniaBackgroundElevated, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
                .id(PairingCodeCellLayoutID.cells)
        } else {
            VStack(spacing: PaeoniaSpacing.space4) {
                codeField
                Text(.pairingCodeEntryShortHint)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .opacity(showShortHint ? 1 : 0)
                    .accessibilityHidden(!showShortHint)
            }
        }
    }

    private var spokenValue: Text {
        code.count > PairingInviteCode.length
            ? Text(.pairingCodeEntryProgress(code.count))
            : Text(verbatim: code).speechSpellsOutCharacters()
    }

    private var field: some View {
        TextField("", text: $code)
            .focused($fieldFocused)
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .textContentType(.oneTimeCode)
            .submitLabel(.go)
            .onSubmit(submit)
            .accessibilityLabel(Text(.pairingInviteCodeLabel))
            .accessibilityValue(spokenValue)
            .accessibilityHint(Text(.pairingCodeEntryFieldHint))
            .accessibilityIdentifier("pairing.codeEntry.field")
    }

    private var codeField: some View {
        PairingCodeCellLayout(length: PairingInviteCode.privateLength) { index in
            PairingCodeCell(
                code: code, index: index, isFocused: fieldFocused && !state.locksCode,
                state: state.locksCode && index >= code.count ? .editing : state,
                isComplete: isComplete && index < code.count, wave: waves
            )
            .id(PairingCodeCellLayoutID.character(index))
        }
        .keyframeAnimator(initialValue: 0.0, trigger: refusals) { [reduceMotion] cells, offset in
            cells.offset(x: reduceMotion ? 0 : offset)
        } keyframes: { _ in
            // The same damped "no" as the photo nudge on profile setup.
            KeyframeTrack {
                CubicKeyframe(-15, duration: 0.07)
                CubicKeyframe(13, duration: 0.09)
                CubicKeyframe(-9, duration: 0.09)
                CubicKeyframe(5, duration: 0.08)
                CubicKeyframe(-2, duration: 0.07)
                CubicKeyframe(0, duration: 0.08)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .id(PairingCodeCellLayoutID.cells)
        .background {
            field
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(.clear)
                .tint(.clear)
                .opacity(0.01)
                .allowsHitTesting(false)
        }
        .focusesCodeFieldOnTap(isFocused: fieldFocused) { fieldFocused = $0 }
    }
}
