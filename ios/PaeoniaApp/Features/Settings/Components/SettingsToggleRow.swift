import SwiftUI

/// A switch on the More tab's menu: the plum icon tile, the title with an optional line of
/// state under it, an info button right after the title, and the switch at the end. The info
/// button opens a popover that says what the switch shares, so the switch needs no screen of
/// its own.
struct SettingsToggleRow<Info: View>: View {
    let title: LocalizedStringResource
    let systemImage: String
    let isOn: Binding<Bool>
    /// The switch stays hidden until the saved choice has loaded, so it never shows a guess.
    let isLoaded: Bool
    /// A choice that is still saving can't be flipped again, so a second tap is never dropped.
    var isSaving = false
    var status: Text?
    @ViewBuilder let info: () -> Info

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Label {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                        Text(title)
                            .foregroundStyle(.paeoniaTextPrimary)
                        if let status {
                            status
                                .font(PaeoniaTypography.caption)
                                .foregroundStyle(.paeoniaTextSecondary)
                        }
                    }
                    SettingsInfoButton(title: title, content: info)
                }
            } icon: {
                SettingsMenuIcon(systemName: systemImage)
            }
            .labelStyle(SettingsMenuLabelStyle())

            Spacer(minLength: 0)

            Toggle(isOn: isOn) {
                Text(title)
            }
            .labelsHidden()
            // Reaches into the row's padding like the icon tile, so the row is as tall as
            // the menu's other rows.
            .padding(.vertical, -PaeoniaSpacing.space4)
            .opacity(isLoaded ? 1 : 0)
            .accessibilityHidden(!isLoaded)
            .disabled(!isLoaded || isSaving)
        }
    }
}

/// The info button after a switch's title. Its popover is as tall as what it says, and
/// scrolls when that is taller than the screen allows.
private struct SettingsInfoButton<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let content: () -> Content

    @State private var isOpen = false
    @State private var contentHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var overhang = PaeoniaSpacing.space12

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Image(systemName: "info.circle")
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .padding(.leading, PaeoniaSpacing.space8)
                .frame(
                    minWidth: PaeoniaSpacing.compactButtonHeight,
                    minHeight: PaeoniaSpacing.compactButtonHeight,
                    alignment: .leading
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // The 44 point target reaches into the row's padding, so the row stays as tall as
        // a row of text.
        .padding(.vertical, -overhang)
        .accessibilityLabel(Text(.settingsInfoLabel(String(localized: title))))
        .popover(isPresented: $isOpen) {
            ScrollView {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                    content()
                }
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(PaeoniaSpacing.space16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(idealWidth: PaeoniaSpacing.focusedContentWidth, idealHeight: contentHeight > 0 ? contentHeight : nil)
            .presentationCompactAdaptation(.popover)
        }
    }
}
