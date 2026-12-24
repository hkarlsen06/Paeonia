import SwiftUI

/// A full-screen scroll view with a centered column inside the system margins.
/// Applying container margins to the stack after measuring can leave the scroll
/// range too short for the last lines of wrapped text or the buttons below them.
package struct PaeoniaReadableScroll<Content: View>: View {
    package var maxWidth = PaeoniaSpacing.readableContentWidth
    package var alignment: HorizontalAlignment = .center
    package var fillsHeight = false
    @ViewBuilder package let content: Content

    package init(
        maxWidth: CGFloat = PaeoniaSpacing.readableContentWidth,
        alignment: HorizontalAlignment = .center,
        fillsHeight: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.maxWidth = maxWidth
        self.alignment = alignment
        self.fillsHeight = fillsHeight
        self.content = content()
    }

    package var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content
                    .paeoniaReadableWidth(in: proxy, maxWidth: maxWidth, alignment: alignment)
                    .frame(minHeight: fillsHeight ? proxy.size.height : nil)
            }
            .scrollIndicators(.hidden)
        }
    }
}

extension View {
    /// For pages that already measure the viewport or mix full-width media
    /// with a reading column. Keep the scroll view as wide as the screen.
    package func paeoniaReadableWidth(
        in proxy: GeometryProxy,
        maxWidth: CGFloat = PaeoniaSpacing.readableContentWidth,
        alignment: HorizontalAlignment = .center
    ) -> some View {
        frame(
            width: max(0, min(proxy.widthInsideMargins, maxWidth)),
            alignment: Alignment(horizontal: alignment, vertical: .top)
        )
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// Keep the choices at the foot of a short explanation. Let them scroll
/// with a longer one, including when a name or translation takes another line.
package struct PaeoniaPrimerLayout<Message: View, Actions: View>: View {
    package var maxWidth = PaeoniaSpacing.focusedContentWidth
    package let message: Message
    package let actions: Actions

    package init(maxWidth: CGFloat = PaeoniaSpacing.focusedContentWidth, message: Message, actions: Actions) {
        self.maxWidth = maxWidth
        self.message = message
        self.actions = actions
    }

    package var body: some View {
        PaeoniaReadableScroll(maxWidth: maxWidth, fillsHeight: true) {
            VStack(spacing: PaeoniaSpacing.space24) {
                Spacer(minLength: PaeoniaSpacing.space24)
                message
                Spacer(minLength: PaeoniaSpacing.space32)
                actions
            }
            .padding(.vertical, PaeoniaSpacing.space24)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}
