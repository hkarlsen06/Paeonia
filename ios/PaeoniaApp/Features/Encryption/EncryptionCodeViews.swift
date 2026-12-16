import SwiftUI

/// A code for the other phone to type, in groups of four. It can't be selected or
/// copied, so it only travels by someone reading it, and VoiceOver spells it out.
/// The trailing slot holds a related action, such as showing the code as a QR code.
struct EncryptionCodeDisplay<Accessory: View>: View {
    let label: LocalizedStringResource
    let code: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            EncryptionCodeHeading(label: label) { accessory }

            Text(verbatim: displayCode)
                .font(PaeoniaTypography.title.monospaced())
                .lineSpacing(PaeoniaSpacing.space8)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(Text(label))
                .accessibilityValue(Text(verbatim: EncryptionCode.grouped(code)).speechSpellsOutCharacters())
                .accessibilityIdentifier("encryption.code.shown")
        }
        .padding(PaeoniaSpacing.space20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
    }

    // Keep the two halves easy to compare and let larger type wrap between groups.
    private var displayCode: String {
        let groups = EncryptionCode.groups(code)
        return [groups.prefix(4), groups.dropFirst(4)]
            .filter { !$0.isEmpty }
            .map { $0.joined(separator: " ") }
            .joined(separator: "\n")
    }
}

extension EncryptionCodeDisplay where Accessory == EmptyView {
    init(label: LocalizedStringResource, code: String) {
        self.init(label: label, code: code) { EmptyView() }
    }
}

/// The small label over a code or a code field, with an optional action at its end.
/// At large text sizes the action moves under the label.
struct EncryptionCodeHeading<Accessory: View>: View {
    let label: LocalizedStringResource
    @ViewBuilder let accessory: Accessory

    var body: some View {
        EncryptionRowContent {
            Text(label)
                .paeoniaEyebrowStyle(foreground: .paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        } accessory: {
            accessory
        }
    }
}

/// Where a person types the code another phone shows. It keeps only characters a
/// code can hold and groups them as the other phone does.
struct EncryptionCodeField<Accessory: View>: View {
    let label: LocalizedStringResource
    @Binding var code: String
    @ViewBuilder let accessory: Accessory

    @FocusState private var isFocused: Bool
    @Environment(PaeoniaBannerCenter.self) private var banners: PaeoniaBannerCenter?
    // At the default size, fit four groups with the same type as the code
    // on the other phone. Let narrow screens and larger text wrap sooner.
    @ScaledMetric(relativeTo: .title2) private var entryWidth: CGFloat = 276

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            EncryptionCodeHeading(label: label) { accessory }

            entry
            if EncryptionCode.isInvalid(code) {
                Label {
                    Text(.encryptionCodeInvalid)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                }
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var entry: some View {
        PaeoniaMultilineTextField(
            text: grouped, label: label,
            prompt: Text(.encryptionCodeFieldFormat).foregroundStyle(.paeoniaTextTertiary)
        )
            .font(PaeoniaTypography.title.monospaced())
            .lineSpacing(PaeoniaSpacing.space8)
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .textContentType(nil)
            .submitLabel(.done)
            .focused($isFocused)
            .frame(maxWidth: entryWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, PaeoniaSpacing.space16)
            .padding(.horizontal, PaeoniaSpacing.space20)
            .background { focusTarget }
            .overlay { fieldBorder }
            .accessibilityValue(EncryptionCode.isInvalid(code)
                ? Text(.encryptionCodeInvalid)
                : Text(.encryptionCodeFieldProgress(EncryptionCode.normalized(code).count)))
            .accessibilityIdentifier("encryption.code.field")
            .onChange(of: code) { banners?.dismiss(for: .encryptionCode) }
            .onDisappear { banners?.dismiss(for: .encryptionCode) }
    }

    // The inset around the editable column focuses the same native field.
    // VoiceOver already has the editable field as its single control.
    private var focusTarget: some View {
        Button { isFocused = true } label: {
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius16)
                .fill(.paeoniaSurfaceSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }

    private var fieldBorder: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius16)
            .strokeBorder(
                isFocused ? Color.paeoniaAccentPrimary : .paeoniaBorder,
                lineWidth: isFocused ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
            )
            .allowsHitTesting(false)
    }

    /// Done dismisses the keyboard. Even a complete code with a pasted
    /// line break must wait for a separate Check or Approve action.
    private var grouped: Binding<String> {
        Binding(
            get: { EncryptionCode.grouped(code) },
            set: { typed in
                code = EncryptionCode.normalized(typed)
                if typed.contains(where: \.isNewline) { isFocused = false }
            }
        )
    }
}

extension EncryptionCodeField where Accessory == EmptyView {
    init(label: LocalizedStringResource, code: Binding<String>) {
        self.init(label: label, code: code) { EmptyView() }
    }
}

struct EncryptionOwnCode: View {
    let code: String

    var body: some View {
        EncryptionCodeDisplay(label: .encryptionVerifyYourCode, code: code) {
            EncryptionPairQRView(code: code, action: .show)
        }
    }
}

/// Settings shows both codes together. The first check shows each on its own step.
/// A scan only fills the field. The person still has to tap Check code.
struct EncryptionCodeSteps<Feedback: View>: View {
    let code: String
    @Binding var typed: String
    var isChecking = false
    var isBusy = false
    var showsOwnCode = true
    let checkIdentifier: String
    let confirmationID: AnyHashable
    let onScan: (String) -> Void
    let check: () -> Void
    @ViewBuilder let feedback: Feedback

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
            if showsOwnCode {
                EncryptionOwnCode(code: code)
            }

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                EncryptionCodeField(label: .encryptionVerifyPartnerCodeField, code: $typed) {
                    EncryptionPairQRView(code: code, action: .scan(onScan))
                }
                Button(action: check) {
                    Text(.encryptionVerifyButton)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isChecking))
                .disabled(isBusy || isChecking || !EncryptionCode.isComplete(typed))
                .accessibilityIdentifier(checkIdentifier)
                .id(confirmationID)
                feedback
            }

            EncryptionDisclosure(title: .encryptionVerifyWhyTitle, identifier: "encryption.verify.whyToggle") {
                Text(.encryptionVerifyWhy)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("encryption.verify.why")
            }
        }
    }
}

#if DEBUG
#Preview {
    @Previewable @State var code = "ab12"
    VStack(spacing: PaeoniaSpacing.space24) {
        EncryptionCodeDisplay(label: .encryptionVerifyYourCode, code: "A1B2C3D4E5F60718293A4B5C6D7E8F90")
        EncryptionCodeField(label: .encryptionVerifyPartnerCodeField, code: $code)
    }
    .padding()
    .preferredColorScheme(.dark)
}
#endif
