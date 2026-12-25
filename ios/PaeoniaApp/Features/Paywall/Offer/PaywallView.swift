import Foundation
import StoreKit
import SwiftUI
import UIKit

/// The subscription offer, shown in the root's screen frame between profile setup
/// and pairing. It shows right away; only the prices wait for the App Store, as
/// placeholders, so nothing jumps when they arrive.
struct PaywallView: View {
    @State private var viewModel: PaywallViewModel
    private let presentationOverride: PaywallPresentationOverride?
    /// The root is checking access after a purchase.
    private let isCheckingAccess: Bool
    /// Who may be let in without a tap. Nil while the root sees a reason not to.
    private let claimant: SubscriptionClaimant?
    private let arrival: PaywallArrivalCue
    private let loadFirstDrawing: @MainActor () async -> UIImage?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// Missing in developer scenarios, which then hide the usage switch.
    @Environment(UsageSharingModel.self) private var usageSharing: UsageSharingModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private let reportablePartner: ReportablePartner?
    private let privacySafetyService: (any PrivacySafetyServicing)?
    let onPurchaseConfirmed: () -> Void
    /// Checks a partner's code typed in the code sheet or pasted as a join link. If it
    /// works the root saves it and shows the join screen.
    let joinCodeSubmission: PairingCodeSubmission
    let audience: PaywallAudience
    let onSignOut: () -> Void
    let onUnpaired: () -> Void
    let onDeleteAccount: () -> Void

    @State private var isConfirmingUnpair = false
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
    @State private var bottomBarHeight: CGFloat = 0
    /// Room for the header, four features, two prices and actions
    /// with the regular gaps. Pick the spacing before the entrance starts.
    private static let minimumRegularHeight: CGFloat = 720
    @ScaledMetric(relativeTo: .body) private var fullOfferHeight = PaywallView.minimumRegularHeight
    /// The offer drops in once the prices are in, so they don't swap in halfway
    /// through the drop. A slow App Store only holds it for a moment.
    @State private var isEntranceReady = false
    /// This phone shows Paeonia's alerts, so the reminder before the trial ends can reach it.
    @State private var alertsAreOn = false
    @State private var scrollPosition = ScrollPosition()
    @State private var isAtTop = true
    @State private var firstDrawing = ImageLoad<PaywallAudience>.loading

    init(
        session: AuthSession?,
        audience: PaywallAudience,
        reportablePartner: ReportablePartner? = nil,
        isCheckingAccess: Bool = false,
        claimant: SubscriptionClaimant? = nil,
        arrival: PaywallArrivalCue = .none,
        loadFirstDrawing: @escaping @MainActor () async -> UIImage? = { nil },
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
        self.claimant = claimant
        self.arrival = arrival
        self.loadFirstDrawing = loadFirstDrawing
        self.audience = audience
        self.reportablePartner = reportablePartner
        self.privacySafetyService = privacySafetyService
        self.onPurchaseConfirmed = onPurchaseConfirmed
        self.joinCodeSubmission = joinCodeSubmission
        self.onSignOut = onSignOut
        self.onUnpaired = onUnpaired
        self.onDeleteAccount = onDeleteAccount
    }

    var body: some View {
        GeometryReader { proxy in
            let scrollsActions = dynamicTypeSize.isAccessibilitySize || bottomBarHeight > proxy.size.height / 2
            let shortScreen = proxy.size.height < max(Self.minimumRegularHeight, fullOfferHeight)
            offer(scrollsActions: scrollsActions)
                .environment(\.compactPaywall, shortScreen && !scrollsActions)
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
            guard !Task.isCancelled else { return }
            isEntranceReady = true
        }
        // Also when the person comes back, maybe from redeeming a code in the App Store.
        .task(id: claimantInView) {
            guard let claimantInView, await viewModel.claimSubscription(for: claimantInView) else { return }
            startOpening(then: onPurchaseConfirmed)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            alertsAreOn = await PushAuthorizationService().alertsEnabled()
        }
        .task(id: audience == .unpairedWithDrawing) {
            guard audience == .unpairedWithDrawing else { return }
            let image = await loadFirstDrawing()
            guard !Task.isCancelled else { return }
            withAnimation(PaeoniaMotion.stateChange) {
                firstDrawing = ImageLoad(image, for: audience)
            }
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
        .onChange(of: viewModel.isPurchasing) { _, purchasing in
            if purchasing { PaeoniaHaptics.purchaseStarted() }
        }
        .sheet(isPresented: $isEnteringInviteCode) {
            PairingCodeEntrySheet(
                title: .pairingCodeEntryTitle,
                message: .paywallInviteSheetMessage,
                submitTitle: .pairingCodeEntrySubmit,
                submission: joinCodeSubmission
            )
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
                isConfirmingUnpair: $isConfirmingUnpair,
                partnerName: audience.partnerNameForCopy,
                onUnpair: unpair
            )
        )
    }
}

private extension PaywallView {
    /// Only while the paywall is what the person sees, and never while they type or paste a partner's
    /// code. Subscribe and Restore call a claim off, so it starts again when they end without letting
    /// the person in.
    var claimantInView: SubscriptionClaimant? {
        let isCovered = isEnteringInviteCode || isShowingPrivacy || isManagingSubscription || isConfirmingUnpair
        return scenePhase == .active && arrival == .none && !isCovered && !actionInProgress ? claimant : nil
    }

    // MARK: - Offer

    var actionInProgress: Bool {
        viewModel.runningAction != nil || isOpening || isCheckingLinkCode
    }

    func offer(scrollsActions: Bool) -> some View {
        // Read the area above the pinned buttons in the same pass that
        // measures the offer. The first screen ends at the top of the bar.
        GeometryReader { proxy in
            scrollingOffer(scrollsActions: scrollsActions, visibleHeight: proxy.size.height)
        }
        .paeoniaBottomBar(spacing: 0) {
            if !scrollsActions {
                measuredBottomBar
                    // The screen frame's own gap leaves the button floating in the tray.
                    .padding(.bottom, -PaeoniaSpacing.space8)
                    .paywallTray()
                    .overlay(alignment: .top) { moreButton.alignmentGuide(.top) { $0[VerticalAlignment.center] } }
                    .paywallArrivalHold(!arrival.releasesEntrance)
            }
        }
    }

    func scrollingOffer(scrollsActions: Bool, visibleHeight: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                FirstScreenOffer(height: scrollsActions || visibleHeight == 0 ? nil : visibleHeight) {
                    VStack(spacing: 0) {
                        offerMargin
                        offerContent
                        offerMargin
                    }
                }
                .paeoniaOpticallyCentered(in: scrollsActions ? 0 : visibleHeight)

                if scrollsActions {
                    measuredBottomBar
                        .paywallArrivalHold(!arrival.releasesEntrance)
                }

                footerActions
                    .padding(.top, PaeoniaSpacing.space16)
                    .paywallArrivalHold(arrival != .none)
            }
            .padding(.bottom, PaeoniaSpacing.space16)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        // The arrival's overlay stops taps but not scrolls, which would move the header away from
        // under the flying mark.
        .scrollDisabled(arrival != .none)
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top < PaeoniaSpacing.space24
        } action: { _, isAtTop in
            self.isAtTop = isAtTop
        }
    }

    var moreButton: some View {
        PaywallMoreButton(isShown: isAtTop) {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionMorph)) {
                scrollPosition.scrollTo(edge: .bottom)
            }
        }
    }

    var offerContent: some View {
        let isVisible = isEntranceReady && arrival.releasesEntrance
        return PaywallContentView(
            audience: audience,
            drawing: headerDrawing,
            hidesHeaderArt: arrival.hidesHeaderArt,
            plans: plans,
            isLoadingPlans: selectedPresentation.isLoading,
            invite: invite,
            isEntranceReady: isVisible,
            billingPeriod: $viewModel.billingPeriod
        )
        .disabled(actionInProgress || !isVisible)
        .accessibilityHidden(true, isEnabled: !isVisible)
    }

    var offerMargin: some View {
        Color.clear.frame(
            minHeight: PaeoniaSpacing.space12, idealHeight: PaeoniaSpacing.space24, maxHeight: PaeoniaSpacing.space24
        )
    }

    var measuredBottomBar: some View {
        bottomBar
            .disabled(actionInProgress)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, PaeoniaSpacing.space24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
    }

    var invite: PaywallInviteEntry? {
        guard audience.allowsInviteEntry else { return nil }
        return PaywallInviteEntry(
            openCodeSheet: { isEnteringInviteCode = true }, joinWithLinkCode: joinWithLinkCode
        )
    }

    var headerDrawing: PaywallHeader.Drawing {
        guard audience == .unpairedWithDrawing else { return .none }
        if let image = firstDrawing.image(for: audience) {
            return .loaded(image)
        }
        return firstDrawing.hasFailed(for: audience) ? .none : .loading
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

        return PaywallBottomCTAView(
            title: title,
            caption: selected.billingDisclosure,
            planCaptions: PaeoniaBillingPeriod.allCases.compactMap { presentation(for: $0).billingDisclosure },
            isEnabled: isEnabled,
            isPurchasing: hasOffer && selected.isPurchasing,
            isLoadingPrices: !hasOffer && selected.isLoading,
            isDone: isOpening,
            onPrimaryAction: {
                if hasOffer {
                    purchase()
                } else {
                    retryProducts()
                }
            }
        )
    }

    /// Apple is still retrying the payment, so the button opens Apple's
    /// subscription sheet instead of buying. When the payment goes through, the
    /// live access feed takes the couple into the app.
    var updatePaymentBar: PaywallBottomCTAView {
        PaywallBottomCTAView(
            title: .paywallPairedPaymentFailedButton,
            caption: nil,
            planCaptions: [],
            isEnabled: !viewModel.isBusyWithStore,
            isPurchasing: false,
            isLoadingPrices: false,
            isDone: isOpening,
            onPrimaryAction: { isManagingSubscription = true }
        )
    }

    var footerActions: some View {
        PaywallFooterActionsView(
            isBusy: actionInProgress,
            isRestoring: viewModel.isRestoring,
            trialReminder: audience.asksToUpdatePayment || selectedPresentation.freeTrial == nil
                ? nil : PaywallTrialReminder.promise(alertsAreOn: alertsAreOn),
            reportablePartner: reportablePartner,
            privacySafetyService: privacySafetyService,
            onReported: onUnpaired,
            onRestorePurchases: restorePurchases,
            onManageSubscription: audience.offersManageSubscription ? { isManagingSubscription = true } : nil,
            onRequestUnpair: audience.isPaired ? { isConfirmingUnpair = true } : nil,
            onRequestPrivacy: audience.isPaired || usageToggle != nil ? { isShowingPrivacy = true } : nil,
            onSignOut: onSignOut,
            onDeleteAccount: onDeleteAccount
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
            let offeredTrial = selectedPresentation.freeTrial != nil
            let didPurchase: Bool
            if let presentationOverride {
                didPurchase = await presentationOverride.onPurchase()
            } else {
                didPurchase = await viewModel.purchaseSelectedProduct()
            }
            if didPurchase {
                startOpening(then: onPurchaseConfirmed)
                if offeredTrial, presentationOverride == nil, !viewModel.claimLetPersonIn {
                    let status = await PaywallTrialReminder.alertStatus()
                    bannerCenter.showNews(.info(message: String(localized: status)))
                }
            }
        }
    }

    func retryProducts() {
        Task {
            await viewModel.loadProducts()
            if viewModel.currentProduct != nil {
                bannerCenter.dismiss(for: .paywallProducts)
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
    func joinWithLinkCode(_ invite: PendingJoinInvite) {
        guard !isCheckingLinkCode else {
            invite.discard()
            return
        }
        isCheckingLinkCode = true
        Task {
            defer { isCheckingLinkCode = false }
            await joinCodeSubmission.submitLink(invite)
        }
    }

    func startOpening(then next: () -> Void) {
        bannerCenter.dismiss(for: .paywallPurchase)
        bannerCenter.dismiss(for: .paywallProducts)
        PaeoniaHaptics.confirmed()
        isOpening = true
        next()
    }

    func unpair() {
        Task {
            if await viewModel.leaveRelationship() {
                bannerCenter.dismiss(for: .leaveRelationship)
                onUnpaired()
            }
        }
    }

    func showBanner(for error: PaywallError?) {
        guard let error else {
            return
        }

        bannerCenter.show(error.bannerContent, for: error.bannerSource)
        viewModel.clearError()
    }
}
