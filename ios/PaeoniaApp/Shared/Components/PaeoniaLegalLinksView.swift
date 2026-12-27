import SwiftUI

struct PaeoniaLegalLinksView: View {
    @State private var activeLink: LegalLink?

    var body: some View {
        // Side by side when they fit, stacked at large text sizes so they do not clip.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                termsLink
                separator
                privacyLink
            }

            VStack(spacing: 0) {
                termsLink
                privacyLink
            }
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextSecondary)
        .legalLinkSheet($activeLink)
    }

    private var termsLink: some View {
        link(.terms, title: .authSignInLegalTerms)
            .accessibilityIdentifier("legal.terms")
    }

    private var privacyLink: some View {
        link(.privacy, title: .authSignInLegalPrivacy)
            .accessibilityIdentifier("legal.privacy")
    }

    private func link(_ link: LegalLink, title: LocalizedStringResource) -> some View {
        Button {
            activeLink = link
        } label: {
            // The tap area reaches past the word, so a short word still sits right beside the dot.
            Text(title)
                .padding(.horizontal, PaeoniaSpacing.space8)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
                .padding(.horizontal, -PaeoniaSpacing.space8)
        }
        // It opens a web page, so VoiceOver and UI tests treat it as a link.
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
    }

    private var separator: some View {
        Text(verbatim: "·")
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityHidden(true)
    }
}
