import SwiftUI

/// Asks whether the person shares usage statistics and crash reports. It is the
/// last page of profile setup, and a sheet for an account that never saw that
/// page. Nothing is sent before they answer. Both answers look the same and are
/// equally easy to pick, because the law asks for a free choice.
struct UsageSharingQuestionView: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        GeometryReader { proxy in
            content(minHeight: proxy.size.height)
        }
    }

    private func content(minHeight: CGFloat) -> some View {
        ScrollView {
            // The spacers have no minimum, so both answers fit on screen without scrolling
            // on the onboarding page and in the shorter sheet.
            VStack(spacing: PaeoniaSpacing.space24) {
                Spacer(minLength: 0)
                message
                Spacer(minLength: 0)
                actions
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, PaeoniaSpacing.space24)
            .frame(minHeight: minHeight)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var message: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            VStack(spacing: PaeoniaSpacing.space16) {
                PaeoniaSymbolBadge(systemName: "chart.bar.fill")

                Text(.usageSharingQuestionTitle)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }

            PaeoniaPointsCard(points: points)

            Text(.usageSharingQuestionFootnote)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextTertiary)
                .multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Every fact the person agrees to: what is sent, what never is, and who stores it.
    private var points: [PaeoniaPoint] {
        [
            PaeoniaPoint(
                symbol: "hand.tap.fill",
                title: .usageSharingQuestionSharedTitle,
                detail: .usageSharingQuestionSharedDetail
            ),
            PaeoniaPoint(
                symbol: "eye.slash.fill",
                title: .usageSharingQuestionNeverTitle,
                detail: .usageSharingQuestionNeverDetail
            ),
            PaeoniaPoint(
                symbol: "building.2.fill",
                title: .usageSharingQuestionStoredTitle,
                detail: .usageSharingQuestionStoredDetail
            ),
        ]
    }

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                onAnswer(true)
            } label: {
                Text(.usageSharingQuestionYes)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            Button {
                onAnswer(false)
            } label: {
                Text(.usageSharingQuestionNo)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            UsageSharingQuestionView { _ in }
                .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                .background(.paeoniaBackgroundPrimary)
        }
        .preferredColorScheme(.dark)
}
#endif
