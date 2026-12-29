import Foundation
import SwiftUI

/// The streak-restore offer: a calm, paywall-styled surface that shows the lost
/// streak as a dim "broken" flame and lets either partner buy it back. On success
/// it turns into a celebratory streak detail screen with the restored count.
struct StreakRestoreView: View {
    @State private var viewModel: StreakRestoreViewModel
    @State private var unusedPayment: UnusedStreakPayment?
    var onClose: () -> Void = {}

    private var restoreDeadline: Date? {
        viewModel.streak.restoreDeadline
    }

    init(viewModel: StreakRestoreViewModel, onClose: @escaping () -> Void = {}) {
        _viewModel = State(initialValue: viewModel)
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            if let restoredCount = viewModel.restoredCount {
                restoredContent(count: restoredCount)
                    .transition(.opacity)
            } else {
                restoreOffer
                    .transition(.opacity)
            }
        }
        // The purchase settles concurrently, so the broken-flame offer dissolves
        // into the restored celebration instead of swapping the instant the
        // transaction lands. A fade only, so Reduce Motion needs no branch.
        .animation(PaeoniaMotion.meaningfulMoment, value: viewModel.restoredCount == nil)
        .task { await viewModel.load() }
        .modifier(UnusedStreakPaymentNotice(
            service: viewModel.storeKitService,
            isInFront: !viewModel.isPurchasing && viewModel.restoredCount == nil,
            shown: $unusedPayment,
            onRead: leaveUnlessRestorable
        ))
        // The shared banner sits under this sheet, so errors show inline (see
        // `errorCaption`). VoiceOver does not see new text on its own, so say it.
        .onChange(of: viewModel.error) { _, error in
            guard let error else { return }
            AccessibilityNotification.Announcement(error.message).post()
        }
        .onChange(of: viewModel.restoredCount != nil) { _, restored in
            if restored { PaeoniaHaptics.confirmed() }
        }
    }

    private var restoreOffer: some View {
        // Draws again when the deadline passes, so the offer goes away while the screen is open.
        DatedView(dates: [restoreDeadline].compactMap(\.self)) { now in
            restoreOfferContent(now: now)
        }
    }

    /// An offer without a deadline can't be bought either.
    nonisolated static func hasEnded(deadline: Date?, now: Date) -> Bool {
        deadline.map { $0 <= now } ?? true
    }

    private func restoreOfferContent(now: Date) -> some View {
        // Once the deadline passes there is nothing left to buy, so the offer gives way to a
        // calm note. The flame stays in the same place in the stack so it does not replay its drain.
        // A payment that waits is not sold again, so the deadline no longer matters to the buyer.
        let isWaiting = viewModel.isAwaitingConfirmation
        let hasEnded = !isWaiting && Self.hasEnded(deadline: restoreDeadline, now: now)

        return PaeoniaReadableScroll(maxWidth: PaeoniaSpacing.focusedContentWidth, fillsHeight: true) {
            VStack(spacing: PaeoniaSpacing.space24) {
                Spacer(minLength: 0)

                PaeoniaStreakFlame(
                    count: viewModel.restorableCount,
                    playsCelebration: false,
                    isBroken: true
                )

                VStack(spacing: PaeoniaSpacing.space8) {
                    Text(title(hasEnded: hasEnded))
                        .font(PaeoniaTypography.heroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)

                    Group {
                        Text(message(hasEnded: hasEnded))
                        if isWaiting {
                            if viewModel.isConfirmationSlow { Text(.streakRestoreWaitingHelp) }
                        } else if !hasEnded, let restoreDeadline {
                            Text(deadlineLine(restoreDeadline))
                        }
                    }
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)

                Spacer(minLength: 0)

                actions(hasEnded: hasEnded)
            }
            .padding(.vertical, PaeoniaSpacing.space32)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .background(.paeoniaSurfacePrimary)
        .closesOnSwipeRight(isEnabled: !viewModel.isPurchasing, perform: onClose)
    }

    private func restoredContent(count: Int) -> some View {
        StreakDetailView(
            streak: restoredStreak(count: count),
            title: .streakRestoreSuccessTitle,
            playsCelebration: true,
            onClose: onClose
        )
    }

    private func restoredStreak(count: Int) -> CoupleStreak {
        CoupleStreak(
            currentCount: count,
            longestCount: max(viewModel.streak.longestCount, count),
            lastQualifiedDate: viewModel.streak.lastQualifiedDate,
            restoreAvailable: false,
            restorableCount: 0,
            restoreDeadline: nil
        )
    }

    private func title(hasEnded: Bool) -> LocalizedStringResource {
        if viewModel.isAwaitingConfirmation { return .streakUnusedPaymentWaitsTitle }
        return hasEnded ? .streakRestoreExpiredTitle : .streakRestoreTitle
    }

    private func message(hasEnded: Bool) -> LocalizedStringResource {
        if viewModel.isAwaitingConfirmation { return .streakRestoreWaitingMessage }
        return hasEnded ? .streakRestoreExpiredMessage : .streakRestoreMessage
    }

    /// "You have until Saturday at 11:59 PM.", in this person's own time zone. The offer lasts two days,
    /// so the weekday is enough. The day and the time are two arguments, because a weekday formatted
    /// together with a time leaves out "at" and "kl.".
    private func deadlineLine(_ deadline: Date) -> LocalizedStringResource {
        let lastMoment = Self.lastMoment(before: deadline)
        return .streakRestoreDeadline(
            lastMoment.formatted(.dateTime.weekday(.wide)), lastMoment.formatted(.dateTime.hour().minute())
        )
    }

    /// The time to write for `deadline`, which is midnight in one partner's time zone. Someone at
    /// that midnight would read "Sunday at 00:00" as having all of Sunday, when the offer is gone
    /// as Sunday starts. They see the last minute of Saturday instead.
    nonisolated static func lastMoment(before deadline: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: deadline) == deadline ? deadline.addingTimeInterval(-60) : deadline
    }

    private func actions(hasEnded: Bool) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            errorCaption

            if hasEnded {
                Button(action: onClose) {
                    Text(.commonDone)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .disabled(viewModel.isPurchasing)
            } else {
                buyButton

                Button(action: onClose) {
                    Text(viewModel.isAwaitingConfirmation ? .commonClose : .streakRestoreNotNow)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
                .disabled(viewModel.isPurchasing)

                PaeoniaLegalLinksView()
            }
        }
    }

    /// The reason the last attempt failed, right above the buttons. It stays until
    /// the next attempt so it is still there when the person looks back at the screen.
    /// A payment that waits is no failure, so the screen says it in place of the offer.
    @ViewBuilder
    private var errorCaption: some View {
        if let error = viewModel.error, error != .paidNotConfirmed {
            Text(verbatim: error.message)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(error.isFailure ? .paeoniaErrorText : .paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buyButton: some View {
        Button(action: buy) {
            if viewModel.isPurchasing || viewModel.isLoading {
                ProgressView().tint(.paeoniaTextInverse)
            } else if viewModel.isAwaitingConfirmation {
                Text(.streakRestoreCheckAgainButton)
            } else if viewModel.needsPriceRetry {
                Text(.paywallProductsRetry)
            } else {
                Text(verbatim: buyTitle)
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        // Not buyable until the price has loaded, and never again once the streak
        // is back, the time is up, or a payment already went through.
        .disabled(
            viewModel.isPurchasing
                || viewModel.isLoading
                || !viewModel.hasFinishedLoadingProducts
                || viewModel.blockingError != nil
        )
        // The spinner fades in over the price label instead of snapping while
        // the App Store purchase settles.
        .animation(PaeoniaMotion.stateChange, value: viewModel.isPurchasing)
    }

    private var buyTitle: String {
        let base = String(localized: .streakRestoreBuyButton)
        guard let price = viewModel.priceText else { return base }
        return "\(base) · \(price)"
    }

    private func leaveUnlessRestorable(afterReading payment: UnusedStreakPayment) {
        Task {
            if await !viewModel.offersAgain(afterReading: payment) { onClose() }
        }
    }

    private func buy() {
        Task {
            if viewModel.needsPriceRetry {
                await viewModel.load()
            } else {
                _ = await viewModel.purchase()
            }
        }
    }
}

#if DEBUG
#Preview("Offer") {
    StreakRestoreView(
        viewModel: StreakRestoreViewModel(
            streak: CoupleStreak(
                currentCount: 1,
                longestCount: 30,
                lastQualifiedDate: "2026-06-26",
                restoreAvailable: true,
                restorableCount: 30,
                restoreDeadline: .now.addingTimeInterval(86_400)
            ),
            userID: nil
        )
    )
    .preferredColorScheme(.dark)
}

#Preview("Time is up") {
    StreakRestoreView(
        viewModel: StreakRestoreViewModel(
            streak: CoupleStreak(
                currentCount: 0,
                longestCount: 30,
                lastQualifiedDate: "2026-06-26",
                restoreAvailable: true,
                restorableCount: 30,
                restoreDeadline: .now.addingTimeInterval(-60)
            ),
            userID: nil
        )
    )
    .preferredColorScheme(.dark)
}
#endif
