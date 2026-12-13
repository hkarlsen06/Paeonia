import SwiftUI

/// The round glass close button in the corner of the note screen.
struct StoryNoteCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 20, weight: .semibold))
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(.commonClose))
    }
}

/// The pill that shares a note, on the keyboard. It dims while there is nothing new to
/// share and shows a spinner while the note is sent.
struct StoryNoteShareButton: View {
    let isEnabled: Bool
    let isSaving: Bool
    let action: () -> Void

    private var looksEnabled: Bool { isEnabled || isSaving }

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Text(.storiesNoteShare)
                    .fixedSize()
                Image(systemName: "paperplane.fill")
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.button)
            .foregroundStyle(looksEnabled ? .paeoniaTextInverse : .paeoniaTextTertiary)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isSaving, spinnerColor: .paeoniaTextInverse))
            .padding(.horizontal, PaeoniaSpacing.space24)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(Capsule().fill(looksEnabled ? .paeoniaAccentPrimary : .paeoniaSurfaceDisabled))
            .contentShape(Capsule())
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(!isEnabled || isSaving)
        .accessibilityLabel(Text(.storiesNoteShare))
    }
}

/// Removes your note, under your avatar on the note screen.
struct StoryNoteRemoveButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(.storiesNoteRemove)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(PaeoniaSpacing.space12)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableRow)
    }
}
