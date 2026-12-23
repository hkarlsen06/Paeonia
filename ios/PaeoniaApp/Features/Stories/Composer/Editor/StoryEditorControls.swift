import SwiftUI

/// A white symbol on a glass circle, as on the story camera and in calls.
struct StoryEditorButton: View {
    let systemImage: String
    let label: LocalizedStringResource
    /// A spinner takes the symbol's place.
    var isWorking = false
    /// Colors the glass, for a setting that is off, like muted sound.
    var tint: Color?
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = PaeoniaSpacing.compactButtonHeight

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .modifier(PaeoniaButtonLoadingModifier(isLoading: isWorking, spinnerColor: .white))
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: Self.size, glass: .regular.tint(tint)))
        .accessibilityLabel(Text(label))
        .accessibilityValue(isWorking ? Text(.commonLoading) : Text(verbatim: ""))
    }
}

/// A slider in a glass capsule like the call zoom slider, with a small and a large symbol at
/// its ends: the words' size, or how solid their box is.
struct StoryEditorSlider: View {
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    let label: LocalizedStringResource
    let smallSymbol: String
    let largeSymbol: String
    let setValue: (CGFloat) -> Void

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: smallSymbol)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { setValue($0) }), in: range)
                .tint(.white)
                .accessibilityLabel(Text(label))
            Image(systemName: largeSymbol)
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space8)
        .paeoniaGlassEffect(.regular, in: Capsule())
    }
}

/// The written description of the photo or video, which VoiceOver reads. Only the couple can read it.
struct StoryDescriptionSheet: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                    PhotoDescriptionField(text: $text, alwaysVisible: true)
                }
                .padding(.vertical, PaeoniaSpacing.space20)
                .contentMargins(for: .container, edges: .horizontal)
                .paeoniaReadableWidth()
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .paeoniaScreenBackground()
            .navigationTitle(Text(.storiesEditorDescription))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PaeoniaToolbarConfirmation(.commonDone) { dismiss() }
                }
            }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
}
