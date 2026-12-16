import SwiftUI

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

/// A sheet for typing or pasting a partner's invite code. The welcome, paywall, invite
/// and join screens use it. Each character pops into its cell with a light tick. A full
/// code submits itself, and the caller's `submission` decides what happens to it. A code
/// the sheet takes lights the cells up left to right with rising taps and a success
/// haptic, and the sheet holds that for a moment before it closes.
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
    @State private var entry = PairingCodeInput()
    @State private var state = PairingCodeEntryState.editing
    @State private var submittedInvite: PendingJoinInvite?
    @State private var refusals = 0
    @FocusState private var fieldFocused: Bool

    private var code: String { entry.code }

    private var invalidEntry: Bool { entry.error != nil }

    var body: some View {
        // The content sits in the middle of the space above the keyboard.
        GeometryReader { proxy in
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: PaeoniaSpacing.space24) {
                        heading
                        if savedInvite == nil {
                            codeField
                        } else {
                            savedCodeField
                        }

                        pasteButton

                        submitButton
                    }
                    .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                    .contentMargins(for: .container, edges: .horizontal)
                    .padding(.top, PaeoniaSpacing.space32)
                    .padding(.bottom, PaeoniaSpacing.space16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .keepsCodeCellsInView(scroller, visibleHeight: proxy.size.height, code: code)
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
        .task(id: state) {
            guard state == .accepted else { return }
            // Signed-out entry only stores the code. Reserve the success feedback
            // for a code the server actually checked.
            guard submission.check != nil else {
                dismiss()
                return
            }
            async let feedback: Void = PaeoniaHaptics.pairingCodeAccepted(
                cells: PairingInviteCode.length, every: PairingCodeCell.waveStep, reduceMotion: reduceMotion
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

    /// A native insertion point lets someone fix one character in a saved code.
    private var savedCodeField: some View {
        TextField("", text: Binding(get: { code }, set: codeChanged))
            .focused($fieldFocused)
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .font(.title2.monospaced())
            .multilineTextAlignment(.center)
            .padding(PaeoniaSpacing.space16)
            .background(.paeoniaBackgroundElevated, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
            .id(PairingCodeCellLayoutID.cells)
            .submitLabel(.go)
            .onSubmit(submit)
            .accessibilityLabel(Text(.pairingInviteCodeLabel))
            .accessibilityIdentifier("pairing.codeEntry.field")
    }

    private var codeField: some View {
        PairingCodeCellLayout { index in
            PairingCodeCell(code: code, index: index, isFocused: fieldFocused, state: state)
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
            TextField("", text: Binding(get: { code }, set: codeChanged))
                .focused($fieldFocused)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .textContentType(.oneTimeCode)
                .submitLabel(.go)
                .foregroundStyle(.clear)
                .tint(.clear)
                .opacity(0.01)
                .allowsHitTesting(false)
                .onSubmit(submit)
                .codeFieldAccessibility(
                    label: .pairingInviteCodeLabel,
                    hint: .pairingCodeEntryFieldHint,
                    code: code,
                    identifier: "pairing.codeEntry.field"
                )
        }
        .focusesCodeFieldOnTap(isFocused: fieldFocused) { fieldFocused = $0 }
    }

    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { strings in
            codeChanged(strings.joined(separator: " "))
        }
        .paeoniaPasteStyle()
        .disabled(state.locksCode)
        .accessibilityIdentifier("pairing.codeEntry.paste")
    }

    private var submitButton: some View {
        Button(action: submit) {
            Text(submitTitle)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(
            isLoading: state == .checking, isComplete: state == .accepted && submission.check != nil
        ))
        .disabled(entry.invite == nil || invalidEntry || state.locksCode)
        .accessibilityIdentifier("pairing.codeEntry.submit")
    }

    private func codeChanged(_ input: String) {
        guard !state.locksCode else { return }
        let previous = code
        guard entry.edit(input) else {
            refuse()
            return
        }
        if state == .refused {
            state = .editing
            bannerCenter.dismiss(for: .pairingCode)
        }
        if code.count < PairingInviteCode.length, code.count > previous.count {
            PaeoniaHaptics.codeCharacterEntered()
        }
        if savedInvite == nil, let invite = entry.invite, invite != submittedInvite {
            submit()
        }
    }

    private func submit() {
        guard !state.locksCode else {
            return
        }

        guard let invite = entry.invite, !invalidEntry else {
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
            if await check(invite.code) {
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
/// `state`: a taken code fills the cells with the accent color in a wave from the
/// first, and a refused one edges them in red. Reduce Motion keeps the colors and
/// drops the pops and the wave.
struct PairingCodeCell: View {
    let code: String
    let index: Int
    let isFocused: Bool
    var state = PairingCodeEntryState.editing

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
        state == .accepted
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
                value: state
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
            .onChange(of: isLit) { _, accepted in
                if accepted, !reduceMotion { waves += 1 }
            }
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

/// Lays out the six code cells in one row, or in two rows of three at accessibility
/// text sizes so the characters can grow without squeezing or clipping.
struct PairingCodeCellLayout<Cell: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ViewBuilder let cell: (Int) -> Cell

    private var cellsPerRow: Int {
        dynamicTypeSize.isAccessibilitySize ? PairingInviteCode.length / 2 : PairingInviteCode.length
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            ForEach(0..<PairingInviteCode.length / cellsPerRow, id: \.self) { row in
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
