import Foundation
import StoreKit
import SwiftUI

/// The subscription offer, shown in the root's screen frame between profile setup
/// and pairing. It shows right away; only the prices wait for the App Store, as
/// placeholders, so nothing jumps when they arrive.
struct PaywallView: View {
    @State private var viewModel: PaywallViewModel
    private let presentationOverride: PaywallPresentationOverride?
    /// The root is checking access after a purchase.
    private let isCheckingAccess: Bool
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// Missing in developer scenarios, which then hide the usage switch.
    @Environment(UsageSharingModel.self) private var usageSharing: UsageSharingModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let onPurchaseConfirmed: () -> Void
    /// Checks a partner's code typed in the code sheet or pasted as a join link. If it
    /// works the root saves it and shows the join screen.
    let joinCodeSubmission: PairingCodeSubmission
    let audience: PaywallAudience
    let onSignOut: () -> Void
    let onUnpaired: () -> Void
    let onDeleteAccount: () -> Void

    @State private var isConfirmingDelete = false
    @State private var isConfirmingUnpair = false
    @State private var isShowingDataExport = false
    @State private var isShowingPrivacy = false
    /// The location switch in the privacy settings. It asks the server when the sheet opens.
    @State private var locationSharing: PaywallLocationSharingModel
    /// The private topics switch in the privacy settings. It asks the server when the sheet opens.
    @State private var privateTopics: PaywallPrivateTopicsModel
    /// The correction request in the privacy settings. It asks the server when the sheet opens.
    @State private var privacyRequests: PrivacySafetyViewModel
    @State private var isEnteringInviteCode = false
    /// The server is checking the code from a pasted link.
    @State private var isCheckingLinkCode = false
    @State private var isManagingSubscription = false
    /// A purchase or restore went through and the next screen is on its
    /// way. The buttons wait instead of offering to buy again. If the access check
    /// ends with the paywall still up, they come back.
    @State private var isOpening = false
    /// The scroll view's height above the buy button.
    @State private var visibleHeight: CGFloat = 0
    @State private var bottomBarHeight: CGFloat = 0
    /// The offer drops in once the prices are in, so they don't swap in halfway
    /// through the drop. A slow App Store only holds it for a moment.
    @State private var isEntranceReady = false

    init(
        session: AuthSession?,
        audience: PaywallAudience,
        isCheckingAccess: Bool = false,
        onPurchaseConfirmed: @escaping () -> Void,
        joinCodeSubmission: PairingCodeSubmission,
        onSignOut: @escaping () -> Void,
        onUnpaired: @escaping () -> Void,
        onDeleteAccount: @escaping () -> Void,
        viewModel: PaywallViewModel? = nil,
        presentationOverride: PaywallPresentationOverride? = nil,
        locationSharingGateway: (any PaywallLocationSharingGateway)? =
            PaywallLocationSharingGatewayFactory.makeDefault(),
        privateTopicsGateway: (any PaywallPrivateTopicsGateway)? =
            PaywallPrivateTopicsGatewayFactory.makeDefault(),
        privacySafetyService: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault()
    ) {
        _viewModel = State(
            initialValue: viewModel ?? PaywallViewModel(userID: session?.id)
        )
        _locationSharing = State(initialValue: PaywallLocationSharingModel(gateway: locationSharingGateway))
        _privateTopics = State(initialValue: PaywallPrivateTopicsModel(gateway: privateTopicsGateway))
        _privacyRequests = State(initialValue: PrivacySafetyViewModel(service: privacySafetyService))
        self.presentationOverride = presentationOverride
        self.isCheckingAccess = isCheckingAccess
        self.audience = audience
        self.onPurchaseConfirmed = onPurchaseConfirmed
        self.joinCodeSubmission = joinCodeSubmission
        self.onSignOut = onSignOut
        self.onUnpaired = onUnpaired
        self.onDeleteAccount = onDeleteAccount
    }

    private var allowsInviteEntry: Bool {
        audience.allowsInviteEntry
    }

    var body: some View {
        GeometryReader { proxy in
            offer(scrollsActions: dynamicTypeSize.isAccessibilitySize || bottomBarHeight > proxy.size.height / 2)
        }
        // Someone asked to update their payment sees no prices, so they load
        // only if the paywall turns into an offer.
        .task(id: audience.asksToUpdatePayment) {
            guard presentationOverride == nil, !audience.asksToUpdatePayment else {
                return
            }
            await viewModel.loadProducts()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            isEntranceReady = true
        }
        .onChange(of: selectedPresentation.isLoading, initial: true) { _, isLoading in
            if !isLoading || audience.asksToUpdatePayment {
                isEntranceReady = true
            }
        }
        .onChange(of: viewModel.error) { _, error in
            showBanner(for: error)
        }
        .onChange(of: isCheckingAccess) { wasChecking, isChecking in
            if wasChecking, !isChecking {
                isOpening = false
            }
        }
        .sensoryFeedback(.success, trigger: viewModel.purchaseSucceeded) { _, succeeded in
            succeeded
        }
        .sheet(isPresented: $isEnteringInviteCode) {
            PairingCodeEntrySheet(
                title: .pairingCodeEntryTitle,
                message: .paywallInviteSheetMessage,
                submitTitle: .pairingCodeEntrySubmit,
                submission: joinCodeSubmission
            )
        }
        .sheet(isPresented: $isShowingDataExport) {
            DataExportScreen()
        }
        .sheet(isPresented: $isShowingPrivacy) {
            PaywallPrivacySheet(
                location: audience.isPaired ? locationSharing : nil,
                privateTopics: privateTopics,
                usageToggle: usageToggle,
                privacyRequests: privacyRequests
            )
        }
        .manageSubscriptionsSheet(isPresented: $isManagingSubscription)
        .modifier(
            PaywallConfirmationAlerts(
                isConfirmingDelete: $isConfirmingDelete,
                isConfirmingUnpair: $isConfirmingUnpair,
                partnerName: audience.partnerNameForCopy,
                onDeleteAccount: onDeleteAccount,
                onUnpair: unpair
            )
        )
    }
}

private extension PaywallView {
    // MARK: - Offer

    func offer(scrollsActions: Bool) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                PaywallContentView(
                    audience: audience,
                    plans: plans,
                    isLoadingPlans: selectedPresentation.isLoading,
                    trialReminder: selectedPresentation.trialReminder(startingAt: .now, calendar: .current),
                    isEntranceReady: isEntranceReady,
                    billingPeriod: $viewModel.billingPeriod
                )
                .padding(.vertical, PaeoniaSpacing.space24)
                // The offer fills the first screen, so restore, legal links and
                // account actions only show once someone scrolls to them.
                .paeoniaOpticallyCentered(in: scrollsActions ? 0 : visibleHeight)

                if scrollsActions {
                    measuredBottomBar
                }

                footerActions
                    .padding(.top, PaeoniaSpacing.space16)
            }
            .padding(.bottom, PaeoniaSpacing.space16)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        // The container already stops at the top of the bottom bar, even though
        // the content insets also count the bar.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.containerSize.height
        } action: { _, height in
            visibleHeight = height
        }
        .paeoniaBottomBar(spacing: 0) {
            if !scrollsActions {
                measuredBottomBar
            }
        }
    }

    var measuredBottomBar: some View {
        bottomBar
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
    }

    /// Trial copy waits until the App Store has said whether this account can
    /// still get the trial, so nobody sees a trial that then disappears.
    func presentation(for period: PaeoniaBillingPeriod) -> PaywallPresentation {
        if let presentationOverride {
            return presentationOverride.presentation(period)
        }

        let isReady = viewModel.isPresentationReady
        return PaywallPresentation(
            billingPeriod: period,
            product: isReady ? viewModel.product(for: period) : nil,
            freeTrial: isReady ? viewModel.freeTrial(for: period) : nil,
            isPurchasing: viewModel.isPurchasing,
            isLoading: viewModel.isLoading || !isReady
        )
    }

    var selectedPresentation: PaywallPresentation {
        presentation(for: viewModel.billingPeriod)
    }

    var plans: [PaywallPlanOption] {
        PaywallPlanOption.options(
            monthly: presentation(for: .monthly),
            yearly: presentation(for: .yearly)
        )
    }

    // MARK: - Bottom bar

    var bottomBar: some View {
        if audience.asksToUpdatePayment {
            return updatePaymentBar
        }

        let selected = selectedPresentation
        let hasOffer = presentationOverride != nil || selected.product != nil
        let canRetry = !hasOffer && !selected.isLoading
        let title: LocalizedStringResource = canRetry ? .paywallProductsRetry : selected.primaryButtonTitle
        let isEnabled: Bool = presentationOverride?.purchaseIsEnabled
            ?? (hasOffer ? selected.primaryButtonIsEnabled : canRetry)
        let invite = allowsInviteEntry
            ? PaywallInviteEntry(openCodeSheet: { isEnteringInviteCode = true }, joinWithLinkCode: joinWithLinkCode)
            : nil

        return PaywallBottomCTAView(
            title: title,
            caption: selected.billingDisclosure,
            isEnabled: isEnabled,
            isBusy: hasOffer ? selected.isPurchasing : selected.isLoading,
            isDone: isOpening,
            onPrimaryAction: {
                if hasOffer {
                    purchase()
                } else {
                    retryProducts()
                }
            },
            invite: invite
        )
    }

    /// Apple is still retrying the payment, so the button opens Apple's
    /// subscription sheet instead of buying. When the payment goes through, the
    /// live access feed takes the couple into the app.
    var updatePaymentBar: PaywallBottomCTAView {
        PaywallBottomCTAView(
            title: .paywallPairedPaymentFailedButton,
            caption: nil,
            isEnabled: !viewModel.isBusyWithStore,
            isBusy: false,
            isDone: isOpening,
            onPrimaryAction: { isManagingSubscription = true },
            invite: nil
        )
    }

    var footerActions: some View {
        PaywallFooterActionsView(
            isBusy: viewModel.runningAction != nil || isOpening,
            isRestoring: viewModel.isRestoring,
            showsUnpair: audience.isPaired,
            onRestorePurchases: restorePurchases,
            onManageSubscription: audience.offersManageSubscription ? { isManagingSubscription = true } : nil,
            onSignOut: onSignOut,
            onRequestUnpair: {
                isConfirmingUnpair = true
            },
            onRequestPrivacy: audience.isPaired || usageToggle != nil ? { isShowingPrivacy = true } : nil,
            onRequestDataExport: {
                isShowingDataExport = true
            },
            onRequestDeleteAccount: {
                isConfirmingDelete = true
            }
        )
    }

    /// The usage switch, for a signed-in person in a build with usage statistics.
    var usageToggle: UsageSharingToggle? {
        guard let usageSharing, PaeoniaAnalytics.isAvailable, usageSharing.userID != nil else {
            return nil
        }
        return UsageSharingToggle(usageSharing)
    }

    // MARK: - Store actions

    func purchase() {
        Task {
            let didPurchase: Bool
            if let presentationOverride {
                didPurchase = await presentationOverride.onPurchase()
            } else {
                didPurchase = await viewModel.purchaseSelectedProduct()
            }
            if didPurchase {
                startOpening(then: onPurchaseConfirmed)
            }
        }
    }

    func retryProducts() {
        Task {
            await viewModel.loadProducts()
            if viewModel.currentProduct != nil {
                bannerCenter.dismiss()
            }
        }
    }

    func restorePurchases() {
        Task {
            if await viewModel.restorePurchases() {
                startOpening(then: onPurchaseConfirmed)
            }
        }
    }

    /// Submits a code from a pasted join link the way the code sheet submits a typed
    /// one. The check says why through the banner when the code does not work, and the
    /// paste button stays for another try.
    func joinWithLinkCode(_ code: String) {
        guard !isCheckingLinkCode else {
            return
        }
        isCheckingLinkCode = true
        Task {
            defer { isCheckingLinkCode = false }
            if await joinCodeSubmission.check?(code) ?? true {
                joinCodeSubmission.accept(code)
            }
        }
    }

    func startOpening(then next: () -> Void) {
        isOpening = true
        next()
    }

    func unpair() {
        Task {
            let didLeave = await viewModel.leaveRelationship()
            if didLeave {
                bannerCenter.dismiss()
                onUnpaired()
            }
        }
    }

    func showBanner(for error: PaywallError?) {
        guard let error else {
            return
        }

        bannerCenter.show(error.bannerContent)
        viewModel.clearError()
    }
}
