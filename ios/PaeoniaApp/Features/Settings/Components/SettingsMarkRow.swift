import SwiftUI

/// Opens the sheet for the mark on this person's pieces in every board game, and shows
/// the mark they have in the row's icon tile.
/// Games asks for it once after setup, and this row is where it changes later.
struct SettingsMarkRow: View {
    let mark: OwnBoardMark
    let loadEditor: @MainActor () async -> BoardMarkEditorModel?

    @State private var editor: BoardMarkEditorModel?
    @State private var isLoading = false

    var body: some View {
        Button {
            Task {
                isLoading = true
                editor = await loadEditor()
                isLoading = false
            }
        } label: {
            HStack {
                OwnBoardMarkPicture(
                    mark: mark, symbol: "gamecontroller.fill", isEditing: editor != nil
                ) { picture in
                    SettingsMenuLabel(.settingsGameMarkTitle, picture: picture)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Image(systemName: "pencil")
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: .paeoniaTextSecondary))
                    .accessibilityHidden(true)
            }
        }
        .disabled(isLoading)
        .accessibilityValue(isLoading ? Text(.commonLoading) : Text(verbatim: ""))
        .accessibilityIdentifier("settings.gameMark")
        .sheet(isPresented: isEditing) {
            if let editor {
                BoardMarkEditorView(model: editor)
                    .analyticsScreen("mark_editor")
            }
        }
    }

    private var isEditing: Binding<Bool> {
        Binding(
            get: { editor != nil },
            set: { isPresented in
                if !isPresented {
                    editor = nil
                }
            }
        )
    }
}
