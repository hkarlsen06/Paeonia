import SwiftUI

extension ToggleStyle where Self == DescribedToggleStyle {
    /// A switch with a description: the title and the switch share the top line, and the
    /// description under them has the whole width.
    static var described: Self { Self() }
}

/// See `ToggleStyle.described`. The toggle's label is a title and an optional description, as the
/// system's own style takes it.
struct DescribedToggleStyle: ToggleStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Group(subviews: configuration.label) { label in
                titleLine {
                    label.first
                    Spacer(minLength: 0)
                    Toggle(configuration)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        // It is a little taller than the title, which sets the height of the line.
                        .padding(.vertical, isLarge ? 0 : -PaeoniaSpacing.space4)
                        .frame(maxWidth: isLarge ? .infinity : nil, alignment: .trailing)
                }
                ForEach(label.dropFirst()) { description in
                    description
                        .font(.subheadline)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    }

    /// At the largest text sizes a title needs the whole width too, so the switch goes under it.
    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    private var titleLine: AnyLayout {
        isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
    }
}
