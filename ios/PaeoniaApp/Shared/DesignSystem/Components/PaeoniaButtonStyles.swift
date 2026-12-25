import SwiftUI

/// Keeps the label in the layout but hidden while `isLoading`, so the button
/// does not change size, and centers a spinner over it.
package struct PaeoniaButtonLoadingModifier: ViewModifier {
    package let isLoading: Bool
    package let spinnerColor: Color

    package init(isLoading: Bool, spinnerColor: Color) {
        self.isLoading = isLoading
        self.spinnerColor = spinnerColor
    }

    package func body(content: Content) -> some View {
        content
            .animation(PaeoniaMotion.pressDown) { $0.opacity(isLoading ? 0 : 1) }
            .overlay {
                ZStack {
                    if isLoading {
                        ProgressView()
                            .tint(spinnerColor)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    }
                }
                .animation(PaeoniaMotion.pressDown, value: isLoading)
                .allowsHitTesting(false)
            }
            .accessibilityValue(isLoading ? String(localized: .commonLoading) : "")
    }
}

/// While `isLoading`, the button keeps its enabled look, shows a spinner, and
/// ignores taps. Pair it with the screen's own guard against double submits.
package struct PaeoniaPrimaryButtonStyle: ButtonStyle {
    private let isLoading: Bool
    private let isComplete: Bool

    package init(isLoading: Bool = false, isComplete: Bool = false) {
        self.isLoading = isLoading
        self.isComplete = isComplete
    }

    package func makeBody(configuration: Configuration) -> some View {
        PaeoniaFilledButton(
            configuration: configuration, role: .primary, isLoading: isLoading, isComplete: isComplete
        )
    }
}

/// Same loading behavior as `PaeoniaPrimaryButtonStyle`.
package struct PaeoniaSecondaryButtonStyle: ButtonStyle {
    private let isLoading: Bool

    package init(isLoading: Bool = false) {
        self.isLoading = isLoading
    }

    package func makeBody(configuration: Configuration) -> some View {
        PaeoniaFilledButton(configuration: configuration, role: .secondary, isLoading: isLoading, isComplete: false)
    }
}

/// The primary look while `isProminent`, otherwise the secondary one. For a button that
/// changes between the two in place: it stays one view, so its colors animate instead of
/// one button fading into another.
package struct PaeoniaProminenceButtonStyle: ButtonStyle {
    package let isProminent: Bool

    package init(isProminent: Bool) {
        self.isProminent = isProminent
    }

    package func makeBody(configuration: Configuration) -> some View {
        PaeoniaFilledButton(
            configuration: configuration, role: isProminent ? .primary : .secondary, isLoading: false, isComplete: false
        )
    }
}

private struct PaeoniaFilledButton: View {
    enum Role {
        case primary
        case secondary
        case destructive
    }

    let configuration: ButtonStyleConfiguration
    let role: Role
    let isLoading: Bool
    let isComplete: Bool

    @Environment(\.isEnabled) private var isEnabled

    private var showsEnabled: Bool { isEnabled || isLoading || isComplete }
    private var pressed: Bool { configuration.isPressed && isEnabled && !isLoading && !isComplete }

    private var labelColor: Color {
        guard showsEnabled else { return .paeoniaTextTertiary }
        return role == .secondary ? .paeoniaTextPrimary : .paeoniaTextInverse
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)

        configuration.label
            .font(PaeoniaTypography.button)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
            .foregroundStyle(labelColor)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: labelColor))
            .background {
                shape.fill(backgroundColor)
                    .overlay {
                        if showsEnabled {
                            shape.strokeBorder(edge, lineWidth: PaeoniaRadius.strokeDefault)
                        }
                    }
                    .animation(PaeoniaMotion.pressDown, value: pressed)
                    .animation(PaeoniaMotion.buttonPress, value: showsEnabled)
            }
            .paeoniaPressFeedback(pressed)
            .contentShape(shape)
            .allowsHitTesting(!isLoading && !isComplete)
    }

    private var edge: LinearGradient {
        let base: Color = role == .secondary ? .paeoniaBorder : .clear
        let rim = role == .secondary
            ? base.mix(with: .paeoniaTextPrimary, by: 0.18)
            : Color.paeoniaTextPrimary.paeoniaShade(.subtle)
        return LinearGradient(
            colors: [rim, base],
            startPoint: .top, endPoint: .bottom
        )
    }

    private var backgroundColor: Color {
        guard showsEnabled else { return .paeoniaSurfaceDisabled }
        switch role {
        case .primary: return pressed ? .paeoniaAccentPressed : .paeoniaAccentPrimary
        case .secondary: return pressed ? .paeoniaSurfacePressed : .paeoniaSurfacePrimary
        case .destructive: return pressed ? .paeoniaDestructivePressed : .paeoniaDestructive
        }
    }
}

package struct PaeoniaQuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    private let isLoading: Bool

    /// Same loading behavior as `PaeoniaPrimaryButtonStyle`.
    package init(isLoading: Bool = false) {
        self.isLoading = isLoading
    }

    private var showsEnabled: Bool { isEnabled || isLoading }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(PaeoniaTypography.button)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
            .foregroundStyle(configuration.role == .destructive ? .paeoniaDestructive : .paeoniaTextSecondary)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: .paeoniaTextSecondary))
            // Tertiary text is too close to secondary to read as off. A disabled
            // control needs no contrast, so it dims instead.
            .opacity(showsEnabled ? 1 : 0.4)
            .background {
                Capsule().fill(Color.paeoniaSurfacePressed)
                    .opacity(configuration.isPressed && isEnabled && !isLoading ? 1 : 0)
                    .animation(PaeoniaMotion.pressDown, value: configuration.isPressed)
            }
            .paeoniaPressFeedback(configuration.isPressed && !isLoading)
            .contentShape(Capsule(style: .continuous))
            .allowsHitTesting(!isLoading)
    }
}

/// A compact circular action, with a 36-point face inside a 44-point tap target.
package struct PaeoniaCircularButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    package var isProminent = true
    package var tint: Color = .paeoniaAccentPrimary
    package var isLoading = false

    package init(isProminent: Bool = true, tint: Color = .paeoniaAccentPrimary, isLoading: Bool = false) {
        self.isProminent = isProminent
        self.tint = tint
        self.isLoading = isLoading
    }

    private var showsEnabled: Bool { isEnabled || isLoading }
    private var labelColor: Color {
        showsEnabled ? (isProminent ? .paeoniaTextInverse : tint) : .paeoniaTextTertiary
    }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(labelColor)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: labelColor))
            .frame(width: 36, height: 36)
            .background(
                showsEnabled ? (isProminent ? tint : tint.paeoniaShade(.subtle)) : .paeoniaSurfaceDisabled,
                in: Circle()
            )
            .paeoniaPressFeedback(configuration.isPressed && !isLoading, scale: 0.95)
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
            .allowsHitTesting(!isLoading)
    }
}

/// A round Liquid Glass button for an icon over content, such as a close button or a map
/// control. The glass reacts to touch the way the system `.glass` style does, but keeps a
/// fixed `face` size inside a tap target of at least 44 points, which `.glass` sizes from its
/// label instead.
package struct PaeoniaGlassCircleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    package var face: CGFloat = 32
    package var glass: Glass = .regular

    package init(face: CGFloat = 32, glass: Glass = .regular) {
        self.face = face
        self.glass = glass
    }

    package func makeBody(configuration: Configuration) -> some View {
        let target = max(face, PaeoniaSpacing.compactButtonHeight)
        return configuration.label
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(width: face, height: face)
            .paeoniaGlassEffect(glass.interactive(), in: Circle(), isPressed: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: target, height: target)
            .contentShape(Rectangle())
    }
}

/// A small Liquid Glass capsule for an action under a line of text in a chat, such as Call back
/// under a missed call. It is as big as its label in the line's caption font, with the icon close
/// to its title. The system `.glass` style pads for a full-size control and sets a `Label`'s icon
/// apart from its title, which left a wide gap in a pill this small. The tap target reaches 44
/// points into the space above and below the capsule.
package struct PaeoniaGlassPillButtonStyle: ButtonStyle {

    package init() {
    }

    @Environment(\.isEnabled) private var isEnabled

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(PillLabelStyle())
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, 6)
            .paeoniaGlassEffect(.regular.interactive(), in: Capsule(), isPressed: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
            .paeoniaTapTarget()
    }

    private struct PillLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) {
                configuration.icon
                    .imageScale(.small)
                configuration.title
            }
        }
    }
}

package struct PaeoniaDestructiveButtonStyle: ButtonStyle {
    package var isLoading = false

    package init(isLoading: Bool = false) {
        self.isLoading = isLoading
    }

    package func makeBody(configuration: Configuration) -> some View {
        PaeoniaFilledButton(
            configuration: configuration, role: .destructive, isLoading: isLoading, isComplete: false
        )
    }
}

extension EnvironmentValues {
    /// The room on each side of a toolbar icon's symbol (`paeoniaToolbarIconFrame`). A navigation
    /// bar spaces its items itself, so it stays 0 there. A pill of glass that a screen draws itself
    /// sets it, so each icon gets a full tap target and the same room from the pill's edge.
    @Entry package var toolbarIconRoom: CGFloat = 0
}

extension View {
    /// The tap target for an icon in a toolbar or a pill of glass. `widestSymbol` is the widest
    /// symbol the button switches between, so the frame keeps its size when the symbol changes, and
    /// a narrow phone gets the same room beside it as wide chat bubbles. Set the font outside this,
    /// so the measuring symbol gets it.
    package func paeoniaToolbarIconFrame(widestSymbol: String) -> some View {
        paeoniaToolbarIconFrame(widestSymbol: widestSymbol) { EmptyView() }
    }

    /// The same, with `badge` centred on the symbol's top trailing corner, so a dot sits on the
    /// icon and not out at the edge of the tap target.
    package func paeoniaToolbarIconFrame(widestSymbol: String, @ViewBuilder badge: () -> some View) -> some View {
        modifier(PaeoniaToolbarIconFrame(widestSymbol: widestSymbol, badge: badge()))
    }
}

private struct PaeoniaToolbarIconFrame<Badge: View>: ViewModifier {
    let widestSymbol: String
    let badge: Badge

    @Environment(\.toolbarIconRoom) private var room

    func body(content: Content) -> some View {
        ZStack {
            Image(systemName: widestSymbol).hidden()
            content
        }
        .overlay(alignment: .topTrailing) {
            badge
                .alignmentGuide(.top) { $0[VerticalAlignment.center] }
                .alignmentGuide(.trailing) { $0[HorizontalAlignment.center] }
        }
        .padding(.horizontal, room)
        .frame(height: PaeoniaSpacing.compactButtonHeight)
    }
}

extension PasteButton {
    /// Paste keeps the system's white lettering. Give it a darker fill without
    /// putting anything in front of the native paste control.
    package func paeoniaPasteStyle() -> some View {
        labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .tint(.paeoniaSurfaceHighlight)
            .background {
                Capsule().stroke(Color.paeoniaAccentEdge, lineWidth: PaeoniaRadius.strokeDefault)
            }
    }
}
