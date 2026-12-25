import SwiftUI

/// Asks whether the person shares usage statistics and error codes, as a sheet
/// after pairing (`RootView.offerPrimersAfterSharing`). Nothing is sent before
/// they answer. Both answers look the same and are
/// equally easy to pick, because the law asks for a free choice.
struct UsageSharingQuestionView: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        PaeoniaPrimerLayout(
            title: .usageSharingQuestionTitle,
            points: points,
            footnote: .usageSharingQuestionFootnote
        ) { compact in
            PaeoniaSymbolBadge(systemName: "chart.bar.fill", compact: compact)
        } actions: {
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
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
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
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            UsageSharingQuestionView { _ in }
        }
        .preferredColorScheme(.dark)
}
#endif
