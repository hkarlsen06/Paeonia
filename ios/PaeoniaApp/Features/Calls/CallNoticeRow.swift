import SwiftUI

/// One notice on the call with buttons: what happened, then what the person can do about it. The words wrap
/// instead of running off the screen, and at accessibility text sizes the buttons go under them, so Stop and ✕
/// stay on screen at every size (`CallNotices`). Each button takes a 44 pt tall tap (`CallNoticeButton`,
/// `CallNoticeDismiss`).
struct CallNoticeRow<Message: View, Actions: View>: View {
    /// Round enough to be a capsule while the row is one line.
    var cornerRadius: CGFloat = 22
    /// False while `actions` draws nothing, so no room is kept for them.
    var hasActions = true
    @ViewBuilder let message: Message
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacks = dynamicTypeSize.isAccessibilitySize
        let layout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space4))
        layout {
            message
                .padding(.trailing, stacks ? PaeoniaSpacing.space12 : 0)
                .fixedSize(horizontal: false, vertical: true)
            if hasActions {
                HStack(spacing: 0) { actions }
                    // A button's own margin lines its capsule up with the words above it.
                    .padding(.leading, stacks ? PaeoniaSpacing.space8 : 0)
                    .padding(.trailing, PaeoniaSpacing.space4)
                    .fixedSize()
            }
        }
        .paeoniaGlassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }
}

/// What a notice with buttons says, after a symbol in its color.
struct CallNoticeMessage: View {
    let text: LocalizedStringResource
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
        }
        .padding(.leading, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
    }
}

/// A notice's button, such as Stop or Open: a small white capsule in a tap 44 pt tall.
struct CallNoticeButton: View {
    let title: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextInverse)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space4)
                .background(.paeoniaTextPrimary, in: Capsule())
                .padding(.horizontal, PaeoniaSpacing.space4)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableIcon)
    }
}

/// The ✕ that closes a notice, a 44 pt square to tap.
struct CallNoticeDismiss: View {
    let label: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(label))
    }
}

extension EnvironmentValues {
    /// How wide a notice may grow before its words wrap: the room across the screen beside the call's bubble or
    /// over the call screen. Unset, a notice is as wide as its words.
    @Entry var callNoticeMaxWidth = CGFloat.infinity
}

/// Lays a notice out as wide as its words, up to `callNoticeMaxWidth`, whatever room its container offers. The
/// bubble hangs its notices off a window narrower than they are, so they must not take its width.
struct CallNoticeWidth: ViewModifier {
    @Environment(\.callNoticeMaxWidth) private var maxWidth

    func body(content: Content) -> some View {
        CallNoticeWidthLayout(maxWidth: maxWidth) { content }
    }
}

private struct CallNoticeWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let notice = subviews.first else { return .zero }
        let width = min(notice.sizeThatFits(.unspecified).width, maxWidth)
        return notice.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
