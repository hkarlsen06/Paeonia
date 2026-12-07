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

    static let size: CGFloat = 44

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .opacity(isWorking ? 0 : 1)
                .overlay {
                    if isWorking { ProgressView().tint(.white) }
                }
                .frame(width: Self.size, height: Self.size)
                .background {
                    Circle().fill(.clear).glassEffect(.regular.tint(tint).interactive(), in: Circle())
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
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
        .glassEffect(.regular, in: Capsule())
    }
}

/// The written description of the photo or video, which VoiceOver reads. Only the couple can read it.
struct StoryDescriptionSheet: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                    PhotoDescriptionField(text: $text, alwaysVisible: true)
                }
                .padding(.vertical, PaeoniaSpacing.space20)
                .contentMargins(for: .container, edges: .horizontal)
            }
            .paeoniaScreenBackground()
            .navigationTitle(Text(.storiesEditorDescription))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(.commonDone, role: .confirm) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
