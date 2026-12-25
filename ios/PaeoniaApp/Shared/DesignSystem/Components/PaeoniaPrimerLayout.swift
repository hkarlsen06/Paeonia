import SwiftUI

/// A sheet that explains something in short points before it asks, such as a permission or a
/// consent. Everything fits on screen without scrolling: when the roomy arrangement is too tall for
/// the phone, the name or the language, a tighter one takes its place. Only text too large for that
/// one scrolls.
package struct PaeoniaPrimerLayout<Artwork: View, Actions: View>: View {
    private let maxWidth: CGFloat
    private let title: LocalizedStringResource
    private let points: [PaeoniaPoint]
    private let footnote: LocalizedStringResource?
    private let artwork: (_ compact: Bool) -> Artwork
    private let actions: Actions

    /// - Parameters:
    ///   - artwork: The picture above the title, or beside it when passed true for the tighter arrangement.
    ///   - actions: The buttons, stacked by the layout.
    package init(
        maxWidth: CGFloat = PaeoniaSpacing.focusedContentWidth,
        title: LocalizedStringResource,
        points: [PaeoniaPoint],
        footnote: LocalizedStringResource? = nil,
        @ViewBuilder artwork: @escaping (_ compact: Bool) -> Artwork,
        @ViewBuilder actions: () -> Actions
    ) {
        self.maxWidth = maxWidth
        self.title = title
        self.points = points
        self.footnote = footnote
        self.artwork = artwork
        self.actions = actions()
    }

    package var body: some View {
        // The width is set before anything is measured, so the text wraps in the
        // measurement as it does on screen.
        GeometryReader { proxy in
            ViewThatFits(in: .vertical) {
                content(compact: false)
                    .paeoniaReadableWidth(in: proxy, maxWidth: maxWidth)
                content(compact: true)
                    .paeoniaReadableWidth(in: proxy, maxWidth: maxWidth)
                ScrollView {
                    content(compact: true)
                        .paeoniaReadableWidth(in: proxy, maxWidth: maxWidth)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func content(compact: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: compact ? PaeoniaSpacing.space16 : PaeoniaSpacing.space24)
            message(compact: compact)
            Spacer(minLength: compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space24)
            VStack(spacing: compact ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) {
                actions
            }
        }
        .padding(.bottom, compact ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12)
    }

    private func message(compact: Bool) -> some View {
        let header = compact
            ? AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space16))
        return VStack(spacing: compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space24) {
            header {
                artwork(compact)
                    .accessibilityHidden(true)

                Text(title)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(compact ? .leading : .center)
                    .accessibilityAddTraits(.isHeader)
            }

            PaeoniaPointsCard(points: points, compact: compact)

            if let footnote {
                Text(footnote)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
