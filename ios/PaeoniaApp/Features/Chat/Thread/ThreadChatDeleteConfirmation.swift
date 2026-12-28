import SwiftUI

/// Asks before the user takes back a message, since it disappears for both of them.
struct ThreadChatDeleteConfirmation: ViewModifier {
    @Bindable var viewModel: ThreadChatViewModel
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    func body(content: Content) -> some View {
        content.alert(
            Text(.dailyChatDeleteTitle),
            isPresented: Binding(
                get: { viewModel.deleteTarget != nil },
                set: { if !$0 { viewModel.cancelDelete() } }
            ),
            presenting: viewModel.deleteTarget
        ) { target in
            Button(role: .destructive) {
                Task {
                    if await viewModel.confirmDelete(target) == .cancelledBeforeSending {
                        bannerCenter.show(.info(message: String(localized: .dailyChatDeleteCancelled)))
                    }
                }
            } label: {
                Text(viewModel.isCancellingSend ? .dailyChatDeleteCancelSend : .dailyChatDeleteAction)
            }
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: { target in
            // The partner can't have seen a message that never left the phone, so the question stands alone.
            if !viewModel.isCancellingSend {
                // Delivery can change while this alert is open. Only the queue can confirm cancellation.
                Text(
                    target.isUnsent
                        ? .dailyChatDeleteUnsentMessage(viewModel.participants.partnerName)
                        : .dailyChatDeleteMessage(viewModel.participants.partnerName)
                )
            }
        }
    }
}

extension View {
    func dailyChatDeleteConfirmation(viewModel: ThreadChatViewModel) -> some View {
        modifier(ThreadChatDeleteConfirmation(viewModel: viewModel))
    }
}
