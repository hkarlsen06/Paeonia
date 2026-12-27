import SwiftUI

/// The steps of a new memory, in order.
enum NewMemoryStep: Hashable {
    case pictures
    case words
    case dayAndPlace
}

/// One step's page: what it asks for, the fields, and the button that goes on.
struct NewMemoryPage<Fields: View, Bar: View>: View {
    let title: LocalizedStringResource
    /// Set while the phone couldn't save the draft. Tries again.
    let retryDraft: (() -> Void)?
    /// True on the page the person types on, where the button stays over the keyboard so the
    /// next step is always one tap away.
    var keepsBarOverKeyboard = false
    @ViewBuilder let fields: Fields
    @ViewBuilder let bar: Bar

    var body: some View {
        if keepsBarOverKeyboard {
            page.safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        } else {
            page.paeoniaBottomBar(spacing: 0) { bottomBar }
        }
    }

    private var page: some View {
        PaeoniaReadableScroll {
            VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                Text(title)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let retryDraft { NewMemoryDraftFailure(retry: retryDraft) }
                fields
            }
            .frame(maxWidth: .infinity)
            .padding(.top, PaeoniaSpacing.space12)
            .padding(.bottom, PaeoniaSpacing.space16)
        }
    }

    private var bottomBar: some View {
        bar
            // A failed save says to try again, so its banner leaves the button free.
            .paeoniaBannerBottomEdge()
            .paeoniaReadableWidth()
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.vertical, PaeoniaSpacing.space12)
            .onboardingBottomBarFade()
    }
}

/// Says that the phone couldn't save the draft, which stays in the open form.
struct NewMemoryDraftFailure: View {
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.memoriesDraftSaveFailed)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Button(.commonTryAgain, action: retry)
                .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }
}

/// How far along the steps are, in the middle of the top bar.
struct NewMemoryProgress: View {
    let step: Int
    let count: Int

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            ForEach(1...count, id: \.self) { index in
                Capsule()
                    .fill(index <= step ? Color.paeoniaAccentPrimary : .paeoniaTextPrimary.paeoniaShade(.subtle))
                    .frame(width: PaeoniaSpacing.space40, height: PaeoniaSpacing.space4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.memoriesNewStep(step, count)))
    }
}
