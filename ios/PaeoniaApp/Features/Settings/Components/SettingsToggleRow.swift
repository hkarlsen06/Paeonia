import SwiftUI

/// A switch on the You tab's menu: the plum icon tile, the title with an optional line of
/// state under it, a button right after the title, and the switch at the end. The button opens
/// a popover that says what the switch shares, or holds the switch's other settings, so the
/// switch needs no screen of its own.
struct SettingsToggleRow<Details: View>: View {
    let title: LocalizedStringResource
    let systemImage: String
    let isOn: Binding<Bool>
    /// The switch stays hidden until the saved choice has loaded, so it never shows a guess.
    let isLoaded: Bool
    /// A choice that is still saving can't be flipped again, so a second tap is never dropped.
    var isSaving = false
    var status: Text?
    var detailKind = SettingsToggleDetailKind.info
    @ViewBuilder let details: () -> Details

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: 0))
    }

    var body: some View {
        Label {
            layout {
                text
                    // The loaded switch reads the same title and status.
                    .accessibilityHidden(isLoaded)
                HStack(spacing: 0) {
                    SettingsDetailButton(title: title, kind: detailKind, content: details)
                    Spacer(minLength: PaeoniaSpacing.space8)
                    toggle
                }
            }
        } icon: {
            SettingsMenuIcon(systemName: systemImage)
        }
        .labelStyle(SettingsMenuLabelStyle())
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(title)
                .foregroundStyle(.paeoniaTextPrimary)
            if let status {
                status
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .monospacedDigit()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var toggle: some View {
        Toggle(isOn: isOn) { text }
            .labelsHidden()
            // Scoped to the opacity, so a value that loads with it doesn't slide the knob.
            .animation(PaeoniaMotion.stateChange) { $0.opacity(isLoaded ? 1 : 0) }
            .accessibilityHidden(!isLoaded)
            .disabled(!isLoaded || isSaving)
            .overlay {
                if !isLoaded {
                    PaeoniaLoadingState {
                        Capsule().fill(Color.paeoniaTextPrimary.paeoniaShade(.subtle))
                    }
                }
            }
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -PaeoniaSpacing.space4)
    }
}

/// What the button after a switch's title opens.
enum SettingsToggleDetailKind {
    /// What the switch shares.
    case info
    /// The switch's other settings.
    case moreSettings

    var systemImage: String {
        switch self {
        case .info: "info.circle"
        case .moreSettings: "ellipsis.circle"
        }
    }

    func accessibilityLabel(for title: LocalizedStringResource) -> LocalizedStringResource {
        switch self {
        case .info: .settingsInfoLabel(String(localized: title))
        case .moreSettings: .settingsMoreLabel(String(localized: title))
        }
    }
}

/// The button after a switch's title. Its popover is as tall as what it holds, and scrolls
/// when that is taller than the screen allows.
private struct SettingsDetailButton<Content: View>: View {
    let title: LocalizedStringResource
    let kind: SettingsToggleDetailKind
    @ViewBuilder let content: () -> Content

    @State private var isOpen = false
    @State private var contentHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Image(systemName: kind.systemImage)
                .font(PaeoniaTypography.body)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.paeoniaTextSecondary)
                .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : PaeoniaSpacing.space8)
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
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -PaeoniaSpacing.space12)
        .accessibilityLabel(Text(kind.accessibilityLabel(for: title)))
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
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(idealWidth: PaeoniaSpacing.focusedContentWidth, idealHeight: contentHeight > 0 ? contentHeight : nil)
            .presentationCompactAdaptation(.popover)
        }
    }
}
