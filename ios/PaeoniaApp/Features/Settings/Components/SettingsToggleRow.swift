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
    /// Opens the button's popover from outside, such as when the switch can't be turned on.
    var showsDetails: Binding<Bool>?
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
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    SettingsTitleWithDetails(
                        title: title, kind: detailKind, isSpoken: !isLoaded, isOpen: showsDetails, content: details)
                    statusLine
                        // The loaded switch reads the same title and status.
                        .accessibilityHidden(isLoaded)
                }
                .fixedSize(horizontal: false, vertical: true)
                // The icon's tap area ends before the switch.
                Spacer(minLength: dynamicTypeSize.isAccessibilitySize ? 0 : PaeoniaSpacing.space12)
                toggle
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
            }
        } icon: {
            SettingsMenuIcon(systemName: systemImage)
        }
        .labelStyle(SettingsMenuLabelStyle())
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status {
            status
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .monospacedDigit()
        }
    }

    private var toggle: some View {
        Toggle(isOn: isOn) {
            Text(title)
            statusLine
        }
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

/// A switch's title with the button right after its last word, on the last line. The icon's place
/// is part of the text, so the two always wrap together.
private struct SettingsTitleWithDetails<Content: View>: View {
    let title: LocalizedStringResource
    let kind: SettingsToggleDetailKind
    /// Whether VoiceOver reads the title here. The button is always its own element.
    let isSpoken: Bool
    let isOpen: Binding<Bool>?
    @ViewBuilder let content: () -> Content

    private struct IconSpace: TextAttribute {}

    var body: some View {
        // The button draws the icon, so this one only keeps its place.
        let space = Text(Image(systemName: kind.systemImage)).foregroundStyle(.clear).customAttribute(IconSpace())
        Text("\(Text(title))\u{A0}\u{A0}\(space)")
            .foregroundStyle(.paeoniaTextPrimary)
            .accessibilityLabel(Text(title))
            .accessibilityHidden(!isSpoken)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    if let text = layouts.first, let place = Self.iconPlace(in: text.layout) {
                        let origin = proxy[text.origin]
                        SettingsDetailButton(title: title, kind: kind, isOpen: isOpen, content: content)
                            .position(x: origin.x + place.midX, y: origin.y + place.midY)
                    }
                }
            }
    }

    private static func iconPlace(in layout: Text.Layout) -> CGRect? {
        for line in layout {
            for run in line where run[IconSpace.self] != nil { return run.typographicBounds.rect }
        }
        return nil
    }
}

/// The button after a switch's title. Its popover is as tall as what it holds, and scrolls
/// when that is taller than the screen allows.
private struct SettingsDetailButton<Content: View>: View {
    let title: LocalizedStringResource
    let kind: SettingsToggleDetailKind
    let outsideIsOpen: Binding<Bool>?
    @ViewBuilder let content: () -> Content

    @State private var opensItself = false
    @State private var contentHeight: CGFloat = 0

    init(
        title: LocalizedStringResource, kind: SettingsToggleDetailKind, isOpen: Binding<Bool>?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.kind = kind
        outsideIsOpen = isOpen
        self.content = content
    }

    private var isOpen: Binding<Bool> { outsideIsOpen ?? $opensItself }

    var body: some View {
        Button {
            isOpen.wrappedValue = true
        } label: {
            Image(systemName: kind.systemImage)
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(kind.accessibilityLabel(for: title)))
        .popover(isPresented: isOpen) {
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
