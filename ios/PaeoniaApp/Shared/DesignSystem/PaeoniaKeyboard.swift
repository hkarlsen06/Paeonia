import SwiftUI
import UIKit

/// The keyboard bar and background taps both resign the current responder, so the
/// focused field also clears its focus ring.
package enum PaeoniaKeyboard {
    /// Resigns whatever is currently first responder, putting the keyboard away.
    package static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

extension View {
    /// Dismisses the keyboard when the user taps anywhere on this view that isn't an
    /// interactive control. A convenience for sighted users, not an accessibility
    /// control, so it intentionally carries no button trait — VoiceOver dismisses the
    /// keyboard through its own affordances. Interactive subviews keep their own taps,
    /// except button rows in a `Form` or `List`: the gesture swallows those, so don't
    /// put it on one. Use `keyboardDoneBar` and `scrollDismissesKeyboard` there.
    package func dismissesKeyboardOnBackgroundTap() -> some View {
        contentShape(Rectangle())
            .onTapGesture {
                PaeoniaKeyboard.dismiss()
            }
    }

    /// Reserve space for dismissal while a field is focused. A floating keyboard toolbar
    /// can cover the last calendar row or the control directly below the field.
    package func keyboardDoneBar(
        isFocused: Bool, surface: Color = .paeoniaBackgroundPrimary, onDone: (() -> Void)? = nil
    ) -> some View {
        modifier(PaeoniaKeyboardBar(isFocused: isFocused, surface: surface, onDone: onDone))
    }
}

private struct PaeoniaKeyboardBar: ViewModifier {
    let isFocused: Bool
    let surface: Color
    let onDone: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showsBar = false
    @State private var docked = false

    private var motion: Animation? { reduceMotion ? nil : PaeoniaMotion.keyboard }

    func body(content: Content) -> some View {
        content
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if showsBar { bar }
            }
            // Focus and the keyboard frame can change in separate passes.
            // Animate both so the bar doesn't leave a step before the
            // keyboard or carry the controls past the bottom of the screen.
            .animation(motion, value: docked)
            .onDockedKeyboardChange { docked = $0 }
            .onChange(of: isFocused, initial: true) { _, focused in
                withAnimation(motion) { showsBar = focused }
            }
    }

    private var bar: some View {
        HStack {
            Spacer()
            if let onDone {
                Button {
                    PaeoniaKeyboard.dismiss()
                    onDone()
                } label: {
                    Text(.commonDone).fontWeight(.semibold)
                }
                .buttonStyle(.glass)
                .tint(.paeoniaTextPrimary)
                .controlSize(.large)
            } else {
                Button(action: PaeoniaKeyboard.dismiss) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.title3.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .accessibilityLabel(Text(.commonHideKeyboard))
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space4)
        .partnerOverlayRegion(.controls)
        .background(surface)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension View {
    /// Puts the keyboard away as soon as a screen is pushed onto `path`. Otherwise
    /// UIKit refocuses the covered screen's field during the pop, and a bar in a
    /// `safeAreaInset` stays under the keyboard it brings back.
    package func dismissesKeyboardOnPush<Element>(_ path: [Element]) -> some View {
        onChange(of: path.count) { oldCount, newCount in
            if newCount > oldCount { PaeoniaKeyboard.dismiss() }
        }
    }
}

extension View {
    /// Pins a bar of buttons to the bottom of the screen. It stays there when the
    /// keyboard opens: the keyboard covers it instead of pushing it up, and it comes
    /// back when the keyboard closes. The content above still makes room for the
    /// keyboard, so a focused field stays visible.
    ///
    /// Only for action bars. An input that belongs above the keyboard, like a chat
    /// composer, should use `safeAreaInset` directly.
    ///
    /// The bar's top is where the banner sits. A bar that holds room it doesn't always
    /// fill passes `marksBannerEdge: false` and marks its real content instead.
    package func paeoniaBottomBar<Bar: View>(
        spacing: CGFloat? = nil,
        marksBannerEdge: Bool = true,
        @ViewBuilder bar: () -> Bar
    ) -> some View {
        modifier(PaeoniaBottomBarModifier(spacing: spacing, marksBannerEdge: marksBannerEdge, bar: bar()))
    }
}

extension EnvironmentValues {
    /// The keyboard on screen belongs to something shown over this view, such as the chat
    /// panel over a game. The view keeps its layout as if no keyboard were up.
    @Entry package var keyboardBelongsElsewhere = false
}

private struct PaeoniaBottomBarModifier<Bar: View>: ViewModifier {
    let spacing: CGFloat?
    let marksBannerEdge: Bool
    let bar: Bar

    @Environment(\.keyboardBelongsElsewhere) private var keyboardBelongsElsewhere
    @State private var isKeyboardDocked = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: spacing) {
                if !isKeyboardDocked || keyboardBelongsElsewhere {
                    bar
                        .paeoniaBannerBottomEdge(isActive: marksBannerEdge)
                }
            }
            .onDockedKeyboardChange { isKeyboardDocked = $0 }
    }
}

extension View {
    /// Reports whether a full keyboard is docked at the bottom of the screen. An
    /// iPad's floating keyboard, or the short shortcut bar shown with a hardware
    /// keyboard, counts as not docked. It fires as the keyboard starts to move, in the
    /// same pass that makes room for it, so layout changed here moves with the keyboard.
    package func onDockedKeyboardChange(_ action: @escaping (Bool) -> Void) -> some View {
        onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
        ) { notification in
            action(isDockedKeyboard(notification))
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { _ in
            action(false)
        }
    }
}

private func isDockedKeyboard(_ notification: Notification) -> Bool {
    guard
        let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
        let screen = notification.object as? UIScreen
    else {
        return false
    }
    // ponytail: fixed height cutoff between the shortcut bar (about 55 points)
    // and the smallest docked keyboard (over 200); revisit if iOS changes either.
    return frame.maxY >= screen.bounds.maxY - 1 && frame.height > 120
}
