import SwiftUI

/// Shows a waiting `UnusedStreakPayment` once the screen is free, and closes the payment when the notice is.
struct UnusedStreakPaymentNotice: ViewModifier {
    let service: any PaeoniaStoreKitServicing
    /// The person can see this screen, and nothing the app knows of is over it.
    let isInFront: Bool
    /// By a sheet that a screen opened itself, or by a call.
    var isCovered: () -> Bool = { false }
    @Binding var shown: UnusedStreakPayment?
    var onRead: (UnusedStreakPayment) -> Void = { _ in }

    func body(content: Content) -> some View {
        let next = isInFront ? service.unusedStreakPayments.first : nil
        content
            // Another answer can come while a notice is open, and then waits for it to close.
            .task(id: shown == nil ? next : nil) {
                guard let next, shown == nil else { return }
                while isCovered() {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
                shown = next
            }
            .sheet(item: $shown) { payment in
                UnusedStreakPaymentView(payment: payment) {
                    service.closeUnusedStreakPayment(payment)
                    shown = nil
                    onRead(payment)
                }
            }
    }
}
