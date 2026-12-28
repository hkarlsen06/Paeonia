import SwiftUI

/// The row in the game settings sheet that opens the mark on this person's
/// pieces. The mark saves from its own sheet, apart from the settings' Save.
struct GameMarkSettingsRow: View {
    let viewModel: GamesViewModel

    @State private var editor: BoardMarkEditorModel?
    @State private var isLoading = false
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = 22

    var body: some View {
        Button {
            isLoading = true
        } label: {
            label
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(isLoading)
        .accessibilityValue(isLoading ? String(localized: .commonLoading) : "")
        .accessibilityIdentifier("games.settings.mark")
        .task(id: isLoading) {
            guard isLoading else { return }
            let result = await viewModel.makeMarkEditor()
            guard !Task.isCancelled else { return }
            editor = result
            isLoading = false
        }
        .sheet(isPresented: isEditing) {
            if let editor {
                BoardMarkEditorView(model: editor)
                    .analyticsScreen("mark_editor")
            }
        }
    }

    private var label: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            icon

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(.boardGamesMarkTitle)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(.gamesSettingsMarkDetail)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)

            Image(systemName: "chevron.right")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextTertiary)
                .frame(minWidth: PaeoniaSpacing.space24)
                .opacity(isLoading ? 0 : 1)
                .overlay { if isLoading { ProgressView() } }
                .accessibilityHidden(true)
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .frame(minHeight: PaeoniaSpacing.buttonHeight)
        .gameRowSurface(
            fill: .paeoniaSurfaceSecondary,
            border: .paeoniaBorder,
            borderWidth: PaeoniaRadius.strokeHairline
        )
    }

    /// The mark takes the symbol's place, so the text beside it never moves.
    private var icon: some View {
        OwnBoardMarkPicture(
            mark: viewModel.ownMark.mark, symbol: Self.symbol, isEditing: editor != nil
        ) { picture in
            Image(systemName: Self.symbol)
                .hidden()
                .overlay {
                    picture?
                        .resizable()
                        .scaledToFit()
                        .frame(width: markSize, height: markSize)
                }
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)
        }
    }

    private static let symbol = "scribble.variable"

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
