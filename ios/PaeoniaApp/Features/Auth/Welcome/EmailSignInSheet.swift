import SwiftUI

/// Sign-in with a code sent by email. The person types their address, then the
/// 6-digit code from the email. A new address gets an account the same way. The
/// banner sits under the sheet, so what went wrong shows under the field.
struct EmailSignInSheet: View {
    /// Returns nil once the code is on its way.
    let onSendCode: (String) async -> EmailSignInError?
    /// Returns nil once signed in. The root then moves on to the next screen.
    let onVerifyCode: (String) async -> EmailSignInError?

    private enum Step: Equatable {
        case email
        case code(sentTo: String)
    }

    /// What the line under the field says.
    private enum Status: Equatable {
        case idle
        case working
        case failed(EmailSignInError)
        case sentNewCode
    }

    private enum Field {
        case email
        case code
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var step = Step.email
    @State private var status = Status.idle
    @State private var email = ""
    @State private var code = ""
    @State private var resendSecondsLeft = 0
    @FocusState private var focusedField: Field?

    private static let codeLength = 6
    private static let resendCooldownSeconds = 30

    private var isWorking: Bool {
        status == .working
    }

    private var typedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        // Laid out from the top, so the switch to the code step, the keyboard and the
        // Paste button's late size move nothing above them.
        GeometryReader { proxy in
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: PaeoniaSpacing.space24) {
                        switch step {
                        case .email:
                            emailStep
                        case let .code(sentTo):
                            codeStep(sentTo: sentTo)
                        }
                    }
                    .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                    .contentMargins(for: .container, edges: .horizontal)
                    .padding(.top, PaeoniaSpacing.space32 + PaeoniaSpacing.space40)
                    .padding(.bottom, PaeoniaSpacing.space16)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .keepsCodeCellsInView(scroller, visibleHeight: proxy.size.height, code: code)
            }
        }
        .paeoniaScreenBackground()
        .preferredColorScheme(.dark)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        // VoiceOver does not read new text under the field on its own.
        .onChange(of: status) { _, newStatus in
            switch newStatus {
            case let .failed(error):
                PaeoniaHaptics.validationError()
                AccessibilityNotification.Announcement(String(localized: error.message)).post()
            case .sentNewCode:
                AccessibilityNotification.Announcement(String(localized: .authEmailResent)).post()
            case .idle, .working:
                break
            }
        }
    }

    // MARK: Email

    @ViewBuilder
    private var emailStep: some View {
        header(title: .authEmailTitle, message: Text(.authEmailMessage))

        VStack(spacing: PaeoniaSpacing.space8) {
            TextField(paeoniaPrompt: .authEmailFieldLabel, text: $email)
            .focused($focusedField, equals: .email)
            .textContentType(.emailAddress)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.send)
            .onSubmit(sendCode)
            .paeoniaTextFieldChrome(isFocused: focusedField == .email) { focusedField = .email }
            .accessibilityIdentifier("auth.email.field")
            .onAppear { focusedField = .email }
            .onChange(of: email) {
                if case .failed = status {
                    status = .idle
                }
            }

            statusLine
        }

        Button(action: sendCode) {
            Text(.authEmailSend)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isWorking))
        .disabled(isWorking || !typedEmail.contains("@"))
        .accessibilityIdentifier("auth.email.send")
    }

    private func sendCode() {
        let address = typedEmail
        guard !isWorking, address.contains("@") else {
            return
        }

        status = .working
        Task {
            if let error = await onSendCode(address) {
                status = .failed(error)
                focusedField = .email
            } else {
                status = .idle
                code = ""
                resendSecondsLeft = Self.resendCooldownSeconds
                step = .code(sentTo: address)
            }
        }
    }

    // MARK: Code

    @ViewBuilder
    private func codeStep(sentTo address: String) -> some View {
        // Verbatim, because Text's Markdown parsing turns the address into a mail link.
        header(title: .authEmailCodeTitle, message: Text(verbatim: String(localized: .authEmailCodeMessage(address))))

        VStack(spacing: PaeoniaSpacing.space8) {
            codeField
            pasteButton
            statusLine
        }

        VStack(spacing: 0) {
            Button {
                resendCode(to: address)
            } label: {
                resendLabel
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .disabled(resendSecondsLeft > 0)
            .accessibilityIdentifier("auth.email.resend")
            .task(id: resendSecondsLeft) {
                guard resendSecondsLeft > 0 else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { resendSecondsLeft -= 1 }
            }

            Button(action: changeEmail) {
                Text(.authEmailChange)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier("auth.email.change")
        }
        .disabled(isWorking)
    }

    @ViewBuilder
    private var resendLabel: some View {
        if resendSecondsLeft > 0 {
            let wait = Duration.seconds(resendSecondsLeft).formatted(.time(pattern: .minuteSecond))
            Text(.authEmailResendWait(wait))
                .paeoniaRollingNumber(Double(resendSecondsLeft))
        } else {
            Text(.authEmailResend)
        }
    }

    /// The code field takes no touches and the number pad has no paste key.
    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { strings in
            code = Self.codeDigits(strings.joined())
        }
        .paeoniaPasteStyle()
        .disabled(isWorking)
        .accessibilityIdentifier("auth.email.paste")
    }

    private static func codeDigits(_ text: String) -> String {
        String(text.filter { $0.isASCII && $0.isNumber }.prefix(codeLength))
    }

    /// An invisible field under the code cells, like the invite code sheet.
    private var codeField: some View {
        PairingCodeCellLayout { index in
            PairingCodeCell(code: code, index: index, isFocused: focusedField == .code)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .id(PairingCodeCellLayoutID.cells)
        .background {
            TextField("", text: $code)
                .focused($focusedField, equals: .code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .foregroundStyle(.clear)
                .tint(.clear)
                .opacity(0.01)
                .allowsHitTesting(false)
                .onChange(of: code) { _, newValue in
                    let digits = Self.codeDigits(newValue)
                    if digits != newValue {
                        code = digits
                        return
                    }
                    guard !digits.isEmpty else { return }
                    if status != .working {
                        status = .idle
                    }
                    if digits.count == Self.codeLength {
                        verifyCode(digits)
                    }
                }
                .codeFieldAccessibility(
                    label: .authEmailCodeLabel, hint: .authEmailCodeHint, code: code, identifier: "auth.email.codeField"
                )
        }
        .focusesCodeFieldOnTap(isFocused: focusedField == .code) { focusedField = $0 ? .code : nil }
        .onAppear { focusedField = .code }
    }

    private func verifyCode(_ code: String) {
        guard !isWorking else {
            return
        }

        status = .working
        Task {
            guard let error = await onVerifyCode(code) else {
                dismiss()
                return
            }
            status = .failed(error)
            self.code = ""
            focusedField = .code
        }
    }

    private func resendCode(to address: String) {
        guard !isWorking else {
            return
        }

        status = .working
        code = ""
        Task {
            if let error = await onSendCode(address) {
                status = .failed(error)
            } else {
                status = .sentNewCode
                resendSecondsLeft = Self.resendCooldownSeconds
            }
            focusedField = .code
        }
    }

    private func changeEmail() {
        status = .idle
        code = ""
        step = .email
    }
}

// MARK: Shared

extension EmailSignInSheet {
    private func header(title: LocalizedStringResource, message: Text) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            message
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The error or the new-code confirmation, or a spinner while a code is checked.
    @ViewBuilder
    private var statusLine: some View {
        switch status {
        case .idle:
            EmptyView()
        case .working:
            if case .code = step {
                ProgressView()
                    .tint(.paeoniaTextSecondary)
                    .accessibilityLabel(Text(.commonLoading))
            }
        case let .failed(error):
            statusText(error.message, color: .paeoniaErrorText)
        case .sentNewCode:
            statusText(.authEmailResent, color: .paeoniaTextSecondary)
        }
    }

    private func statusText(_ text: LocalizedStringResource, color: Color) -> some View {
        Text(text)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }
}

extension EmailSignInError {
    var message: LocalizedStringResource {
        switch self {
        case .invalidEmail: .authEmailErrorInvalidEmail
        case .wrongCode: .authEmailErrorWrongCode
        case .codeExpired: .authEmailErrorCodeExpired
        case .tooManyTries: .authEmailErrorTooManyTries
        case .failed(.offline): .commonOfflineMessage
        case .failed(.other): .commonActionFailedMessage
        }
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            EmailSignInSheet(
                onSendCode: { _ in nil },
                onVerifyCode: { _ in .wrongCode }
            )
        }
        .preferredColorScheme(.dark)
}
#endif
