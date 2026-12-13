import SwiftUI

/// The centered idea button or selected idea above the canvas.
struct ExquisiteCorpseIdeaRow: View {
    let idea: String?
    let canAsk: Bool
    let onAsk: () -> Void
    let onShuffle: () -> Void
    let onRemove: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack {
            if let idea {
                chip(idea)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: Self.rise)))
            } else if canAsk {
                askButton
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
        // Only the chip coming and going. A shuffle changes the text, not this.
        .animation(reduceMotion ? PaeoniaMotion.stateChange : PaeoniaMotion.cardReveal, value: idea != nil)
        .onChange(of: idea) { old, new in
            // Focus is on a button that just changed or went away, so say the idea.
            guard let new, new != old else { return }
            AccessibilityNotification.Announcement(String(localized: .exquisiteCorpseIdeaA11Y(new))).post()
        }
    }

    private var askButton: some View {
        Button {
            PaeoniaHaptics.selection()
            onAsk()
        } label: {
            HStack(spacing: PaeoniaSpacing.space4) {
                Image(systemName: "lightbulb")
                Text(verbatim: "?")
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .accessibilityLabel(Text(.exquisiteCorpseIdeaAsk))
    }

    private func chip(_ idea: String) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            Text(idea)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .padding(.top, stacked ? PaeoniaSpacing.space8 : 0)
                .padding(.leading, PaeoniaSpacing.space16)
                .padding(.trailing, stacked ? PaeoniaSpacing.space16 : PaeoniaSpacing.space4)
                .accessibilityLabel(Text(.exquisiteCorpseIdeaA11Y(idea)))
            HStack(spacing: stacked ? PaeoniaSpacing.space16 : 0) {
                iconButton("shuffle", color: .paeoniaAccentPrimary, label: .exquisiteCorpseIdeaShuffle) {
                    onShuffle()
                }
                iconButton("xmark", color: .paeoniaTextSecondary, label: .exquisiteCorpseIdeaRemove) {
                    onRemove()
                }
            }
        }
        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
        .background(.paeoniaSurfacePrimary, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius24))
        // A quick cross-fade of the text on a shuffle, and the chip resizing with it.
        .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: idea)
    }

    private func iconButton(
        _ systemName: String,
        color: Color,
        label: LocalizedStringResource,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PaeoniaHaptics.selection()
            action()
        } label: {
            Image(systemName: systemName)
                .font(PaeoniaTypography.caption.weight(.bold))
                .foregroundStyle(color)
                .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(label))
    }

    private static let rise: CGFloat = 6
}

#if DEBUG
private struct ExquisiteCorpseIdeaRowPreview: View {
    private static let ideas = ["a grandma", "a robot", "a very tired knight", "duck feet"]
    @State private var index: Int?

    var body: some View {
        ExquisiteCorpseIdeaRow(
            idea: index.map { Self.ideas[$0] },
            canAsk: true,
            onAsk: { index = 0 },
            onShuffle: { index = ((index ?? 0) + 1) % Self.ideas.count },
            onRemove: { index = nil }
        )
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.paeoniaBackgroundSecondary)
        .preferredColorScheme(.dark)
    }
}

#Preview {
    ExquisiteCorpseIdeaRowPreview()
}
#endif
