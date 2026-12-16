import SwiftUI

/// A sheet for typing, pasting or scanning a partner's invite. The welcome, paywall, invite
/// and join screens use it. Each character pops into its cell with a light tick. Only
/// Continue submits, so a typo never spends the one try a private code has. A full
/// private code or a pasted link lights the cells up left to right with rising taps
/// as soon as it is in, and again when a different one replaces it. An older code
/// lights them once the sheet takes it. A taken
/// code gets a success haptic, and the sheet holds that for a moment before it closes.
struct PairingCodeEntrySheet: View {
    let title: LocalizedStringResource
    var message: LocalizedStringResource?
    let submitTitle: LocalizedStringResource
    let submission: PairingCodeSubmission
    var savedInvite: PendingJoinInvite?
    var recovering = false

    /// How long the lit cells stay on screen before the sheet closes. Long enough for
    /// the wave to reach the last cell and settle.
    private static let acceptedHold: Duration = .milliseconds(650)

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @PairingCameraScene private var codeScene
    @State private var entry = PairingCodeInput()
    @State private var state = PairingCodeEntryState.editing
    @State private var submittedInvite: PendingJoinInvite?
    @State private var refusals = 0
    /// Each wave of taps also runs across the lit cells.
    @State private var waves = 0
    @FocusState private var fieldFocused: Bool

    private var code: String { entry.code }

    private var invalidEntry: Bool { entry.error != nil }

    private var isComplete: Bool { entry.completeInvite != nil && state != .refused }

    var body: some View {
        // The content sits in the middle of the space above the keyboard.
        GeometryReader { proxy in
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: PaeoniaSpacing.space16) {
                        heading
                        editor
                        inviteActions
                        submitButton
                    }
                    .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                    .contentMargins(for: .container, edges: .horizontal)
                    .padding(.top, PaeoniaSpacing.space24)
                    .padding(.bottom, PaeoniaSpacing.space16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: proxy.size.height) { scrollToInput(scroller) }
                .onChange(of: code.count) { scrollToInput(scroller) }
            }
        }
        .paeoniaScreenBackground()
        // The sheet covers the root's banner, so it mounts its own copy of the same
        // banner to show errors above itself.
        .paeoniaBanner(bannerCenter)
        .preferredColorScheme(.dark)
        // The keyboard opens with the sheet. Start at the height it will need.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(state == .accepted)
        .onAppear {
            entry = PairingCodeInput(saved: savedInvite, recovering: recovering)
            fieldFocused = true
        }
        .task(id: isComplete ? code : nil) {
            guard isComplete, state == .editing else { return }
            if reduceMotion {
                PaeoniaHaptics.codeCharacterEntered()
            } else {
                waves += 1
                await PaeoniaHaptics.pairingCodeWave(cells: code.count, every: PairingCodeCell.waveStep)
            }
        }
        .task(id: state) {
            guard state == .accepted else { return }
            // Signed-out entry only stores the code. Reserve the success feedback
            // for a code the server actually checked.
            guard submission.check != nil else {
                dismiss()
                return
            }
            // A complete code had its wave as soon as it was in.
            let cells = isComplete ? 0 : code.count
            if cells > 0, !reduceMotion { waves += 1 }
            async let feedback: Void = PaeoniaHaptics.pairingCodeAccepted(
                cells: cells, every: PairingCodeCell.waveStep, reduceMotion: reduceMotion
            )
            try? await Task.sleep(for: Self.acceptedHold)
            guard !Task.isCancelled else { return }
            await feedback
            dismiss()
        }
        .onDisappear {
            if state == .accepted, let submittedInvite {
                submission.accept(submittedInvite)
            } else {
                entry.discardEdits()
            }
        }
    }

    private func scrollToInput(_ scroller: ScrollViewProxy) {
        if savedInvite == nil {
            let index = min(code.count, PairingInviteCode.privateLength - 1)
            scroller.scrollTo(PairingCodeCellLayoutID.character(index))
        } else {
            scroller.scrollTo(PairingCodeCellLayoutID.cells)
        }
    }

    private var editor: some View {
        let covered = codeScene != .active
        return PairingCodeEditor(
            code: Binding(get: { code }, set: { text in changeCode { $0.edit(text) } }), fieldFocused: $fieldFocused,
            changingSaved: savedInvite != nil, state: state, isComplete: isComplete, waves: waves, refusals: refusals,
            showShortHint: state == .editing && entry.submittableInvite != nil && entry.completeInvite == nil,
            submit: submit
        )
        .privacySensitive()
        .opacity(covered ? 0 : 1)
        .accessibilityHidden(covered)
        .disabled(covered)
    }

    private var heading: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            if let detail = entry.error ?? message {
                Text(detail)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(invalidEntry ? .paeoniaErrorText : .paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(invalidEntry ? "pairing.codeEntry.invalid" : "pairing.codeEntry.message")
            }
        }
    }

    private var inviteActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) { pasteAndScan }
            VStack(spacing: PaeoniaSpacing.space8) { pasteAndScan }
        }
        .disabled(state.locksCode || codeScene != .active)
    }

    @ViewBuilder private var pasteAndScan: some View {
        PasteButton(payloadType: String.self) { strings in
            changeCode { $0.paste(strings) }
        }
        .paeoniaPasteStyle()
        .accessibilityIdentifier("pairing.codeEntry.paste")

        PairingInvitationScanButton(
            submission: PairingCodeSubmission(check: submission.check, accept: scanned),
            onEnterCode: { fieldFocused = true }
        )
        .accessibilityIdentifier("pairing.codeEntry.scanQR")
    }

    private func scanned(_ invite: PendingJoinInvite) {
        entry.discardEdits()
        entry = PairingCodeInput(saved: invite)
        submittedInvite = invite
        accept()
    }

    private var submitButton: some View {
        Button(action: submit) {
            Text(submitTitle)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(
            isLoading: state == .checking, isComplete: state == .accepted && submission.check != nil
        ))
        .disabled(entry.submittableInvite == nil || state.locksCode || codeScene != .active)
        .accessibilityIdentifier("pairing.codeEntry.submit")
    }

    private func changeCode(_ change: (inout PairingCodeInput) -> Bool) {
        guard !state.locksCode, codeScene == .active else { return }
        let previous = code
        guard change(&entry) else {
            refuse()
            return
        }
        if state == .refused {
            state = .editing
            bannerCenter.dismiss(for: .pairingCode)
        }
        if entry.completeInvite == nil, code.count > previous.count {
            PaeoniaHaptics.codeCharacterEntered()
        }
    }

    private func submit() {
        guard !state.locksCode, codeScene == .active else {
            return
        }

        guard let invite = entry.submittableInvite else {
            fieldFocused = true
            return
        }

        submittedInvite = invite
        guard let check = submission.check else {
            accept()
            return
        }

        state = .checking
        Task {
            if await check(invite) {
                accept()
            } else {
                refuse()
            }
        }
    }

    /// The submission's `accept` runs in `onDisappear`, after the sheet has closed.
    private func accept() {
        bannerCenter.dismiss(for: .pairingCode)
        state = .accepted
    }

    private func refuse() {
        state = .refused
        if !reduceMotion { refusals += 1 }
        PaeoniaHaptics.validationError()
        fieldFocused = true
    }
}

/// One character of a typed code. The cell where the next character goes is outlined
/// while the field has focus, and a character that lands pops its cell. The email
/// sign-in sheet uses it for its code too. The pairing code sheet also passes its
/// `state`: a complete or taken code fills the cells with the accent color in a wave
/// from the first, and a refused one edges them in red. Reduce Motion keeps the
/// colors and drops the pops and the wave.
struct PairingCodeCell: View {
    let code: String
    let index: Int
    let isFocused: Bool
    var state = PairingCodeEntryState.editing
    var isComplete = false
    /// A new value runs the wave across the lit cells.
    var wave = 0

    /// How long after the cell before it each cell lights up when a code is taken.
    static let waveStep: TimeInterval = 0.05

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var height: CGFloat = 56
    @State private var pops = 0
    @State private var waves = 0

    private var isFilled: Bool {
        index < code.count
    }

    private var isLit: Bool {
        state == .accepted || (isComplete && state != .refused)
    }

    var body: some View {
        let characters = Array(code)
        let isCurrent = isFocused && state == .editing && index == characters.count
        // A keyframe of no length makes the scale undefined and hid the first cell.
        let waveDelay = max(Double(index) * Self.waveStep, 0.01)

        Text(isFilled ? String(characters[index]) : "")
            .font(.system(.title2, design: .rounded).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(isLit ? Color.paeoniaTextInverse : .paeoniaTextPrimary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: height)
            .background(isLit ? Color.paeoniaAccentPrimary : .paeoniaBackgroundElevated)
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                    .strokeBorder(
                        borderColor(isCurrent: isCurrent),
                        lineWidth: isCurrent || state != .editing
                            ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
                    )
            }
            .shadow(color: Color.paeoniaAccentPrimary.paeoniaShade(.strong).opacity(isLit ? 1 : 0), radius: 12)
            .animation(
                isLit && !reduceMotion
                    ? PaeoniaMotion.stateChange.delay(waveDelay) : PaeoniaMotion.stateChange,
                value: Look(state: state, isLit: isLit)
            )
            .keyframeAnimator(initialValue: 1.0, trigger: pops) { [reduceMotion] cell, scale in
                cell.scaleEffect(reduceMotion ? 1 : scale)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(1.12, duration: 0.08, spring: .snappy)
                    SpringKeyframe(1, duration: 0.3, spring: .bouncy)
                }
            }
            .keyframeAnimator(initialValue: 1.0, trigger: waves) { [reduceMotion] cell, scale in
                cell.scaleEffect(reduceMotion ? 1 : scale)
            } keyframes: { [waveDelay] _ in
                KeyframeTrack {
                    LinearKeyframe(1, duration: waveDelay)
                    SpringKeyframe(1.1, duration: 0.12, spring: .snappy)
                    SpringKeyframe(1, duration: 0.35, spring: .bouncy)
                }
            }
            .onChange(of: isFilled) { _, filled in
                if filled, !reduceMotion { pops += 1 }
            }
            .onChange(of: wave) {
                if isLit, !reduceMotion { waves += 1 }
            }
    }

    /// A full code lights up while the state stays the same.
    private struct Look: Equatable {
        let state: PairingCodeEntryState
        let isLit: Bool
    }

    private func borderColor(isCurrent: Bool) -> Color {
        switch state {
        case .refused:
            return .paeoniaError
        case .checking, .accepted:
            return .paeoniaAccentPrimary
        case .editing:
            if isCurrent {
                return .paeoniaAccentPrimary
            }
            if isFilled {
                return Color.paeoniaAccentPrimary.paeoniaShade(.medium)
            }
            return Color.paeoniaTextTertiary.paeoniaShade(.soft)
        }
    }
}

enum PairingCodeCellLayoutID: Hashable {
    case cells
    case character(Int)
}

extension View {
    /// At the largest text sizes on a short screen the cells take two rows, and the keyboard
    /// can cover the second. Scrolls the cells' bottom edge into view when the keyboard
    /// changes the visible height and as the code grows. Put it on the scroll view, and
    /// `.id(PairingCodeCellLayoutID.cells)` on the cells.
    func keepsCodeCellsInView(_ scroller: ScrollViewProxy, visibleHeight: CGFloat, code: String) -> some View {
        onChange(of: visibleHeight) { scroller.scrollTo(PairingCodeCellLayoutID.cells, anchor: .bottom) }
            .onChange(of: code.count) { scroller.scrollTo(PairingCodeCellLayoutID.cells, anchor: .bottom) }
    }

    /// Makes the invisible text field behind the code cells the one element VoiceOver
    /// reads, over the cells' whole frame, with the code spelled out. The cells are hidden
    /// from accessibility. Otherwise VoiceOver finds a second, unnamed text field where the
    /// keyboard's focus is.
    func codeFieldAccessibility(
        label: LocalizedStringResource,
        hint: LocalizedStringResource,
        code: String,
        identifier: String
    ) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(code).speechSpellsOutCharacters())
            .accessibilityHint(Text(hint))
            .accessibilityIdentifier(identifier)
    }

    /// Focuses the hidden text field under the code cells when someone taps them.
    func focusesCodeFieldOnTap(isFocused: Bool, setFocused: @escaping (Bool) -> Void) -> some View {
        modifier(CodeFieldTap(isFocused: isFocused, setFocused: setFocused))
    }
}

/// Closing the floating iPad keypad with a tap outside it leaves the field focused, so
/// focusing it again changes nothing and the keypad stays away. The keypad posts no
/// keyboard notifications, so when no docked keyboard is up, a tap drops the focus
/// and gives it back, which brings the keypad back. A docked keyboard is left alone,
/// because dropping the focus would slide it down and up again.
private struct CodeFieldTap: ViewModifier {
    let isFocused: Bool
    let setFocused: (Bool) -> Void

    @State private var keyboardIsDocked = true

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture {
                guard isFocused, !keyboardIsDocked else {
                    setFocused(true)
                    return
                }
                setFocused(false)
                Task { setFocused(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardIsDocked = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardIsDocked = false
            }
    }
}

/// Each group of six wraps to two rows at accessibility text sizes.
struct PairingCodeCellLayout<Cell: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var length = PairingInviteCode.length
    @ViewBuilder let cell: (Int) -> Cell

    private var cellsPerRow: Int {
        dynamicTypeSize.isAccessibilitySize ? PairingInviteCode.length / 2 : PairingInviteCode.length
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            ForEach(0..<length / cellsPerRow, id: \.self) { row in
                HStack(spacing: PaeoniaSpacing.space8) {
                    ForEach(0..<cellsPerRow, id: \.self) { column in
                        cell(row * cellsPerRow + column)
                    }
                }
            }
        }
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            PairingCodeEntrySheet(
                title: .welcomeInviteCodeTitle,
                submitTitle: .welcomeInviteCodeContinue,
                submission: PairingCodeSubmission(accept: { _ in })
            )
            .environment(PaeoniaBannerCenter())
        }
        .preferredColorScheme(.dark)
}
#endif
