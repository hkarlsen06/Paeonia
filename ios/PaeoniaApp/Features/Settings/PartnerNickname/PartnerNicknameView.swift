import SwiftUI

/// The screen behind the You tab's nickname row: one field for what the person calls their partner.
///
/// While there are unsaved edits the back button steps aside for Cancel, like the profile screen, so a
/// stray swipe never throws away typed text. Save sits at the bottom within thumb reach, under the
/// keyboard while it is open, so Done saves too. The You tab shows the banner for the result, so it
/// still appears if the person has moved on.
struct PartnerNicknameView: View {
    let editor: PartnerNicknameEditorModel
    /// The partner's own name. The editor is the one screen that shows it next to the nickname.
    let partnerAccountName: String?
    let savedNickname: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        Form {
            fieldSection
            if editor.hasSavedNickname {
                removeSection
            }
        }
        .paeoniaGroupedList()
        .navigationTitle(Text(.settingsPartnerNicknameTitle))
        .navigationBarTitleDisplayMode(.inline)
        .paeoniaBottomBar {
            if showsSaveBar {
                saveBar
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: showsSaveBar)
        .navigationBarBackButtonHidden(holdsUnsavedEdits)
        .toolbar {
            if holdsUnsavedEdits {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        PaeoniaKeyboard.dismiss()
                        editor.discard()
                    } label: {
                        Text(.commonCancel)
                    }
                    .tint(.paeoniaTextPrimary)
                }
            }
        }
        .keyboardDoneBar(isFocused: isFieldFocused, onDone: save)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: savedNickname, initial: true) { _, nickname in
            editor.updateSavedNickname(nickname)
        }
        .task { isFieldFocused = true }
    }

    private var partnerNameForCopy: String {
        partnerAccountName ?? String(localized: .pairingCelebrationPartnerName)
    }

    private var fieldSection: some View {
        Section {
            TextField(
                text: Binding(get: { editor.text }, set: editor.setText),
                prompt: Text(verbatim: partnerNameForCopy).foregroundStyle(.paeoniaTextTertiary)
            ) {
                Text(.settingsPartnerNicknameFieldLabel)
            }
            .focused($isFieldFocused)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit(save)
            .disabled(editor.isSaving)
            .accessibilityIdentifier("settings.partnerNickname.field")
        } footer: {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                if editor.isTooLong {
                    Text(.settingsPartnerNicknameTooLong(PartnerName.maxNicknameLength))
                        .foregroundStyle(.paeoniaWarning)
                }
                Text(.settingsPartnerNicknameFooter)
            }
        }
        .listRowBackground(Color.paeoniaSurfacePrimary)
    }

    private var removeSection: some View {
        Section {
            Button {
                PaeoniaKeyboard.dismiss()
                Task { await editor.remove() }
            } label: {
                Label {
                    Text(.settingsPartnerNicknameRemove)
                        .foregroundStyle(.paeoniaTextPrimary)
                } icon: {
                    Image(systemName: "arrow.uturn.backward")
                }
            }
            .disabled(editor.isSaving)
            .accessibilityIdentifier("settings.partnerNickname.remove")
        }
        .listRowBackground(Color.paeoniaSurfacePrimary)
    }

    private var holdsUnsavedEdits: Bool {
        editor.hasChanges && !editor.isSaving
    }

    private var showsSaveBar: Bool {
        editor.hasChanges || editor.isSaving
    }

    /// Done saves, above the keyboard and on it. The editor ignores it while there is nothing to save.
    private func save() {
        PaeoniaKeyboard.dismiss()
        Task { await editor.save() }
    }

    private var saveBar: some View {
        Button(action: save) {
            Text(.settingsPartnerNicknameSave)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: editor.isSaving))
        .disabled(!editor.canSave)
        .accessibilityLabel(Text(editor.isSaving ? .settingsProfileSaving : .settingsPartnerNicknameSave))
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space12)
        .paeoniaReadableWidth()
        .onboardingBottomBarFade()
        .accessibilityIdentifier("settings.partnerNickname.save")
    }
}

#Preview {
    NavigationStack {
        PartnerNicknameView(
            editor: PartnerNicknameEditorModel(gateway: nil),
            partnerAccountName: "Oda",
            savedNickname: "Oda 🌸"
        )
    }
    .preferredColorScheme(.dark)
}
