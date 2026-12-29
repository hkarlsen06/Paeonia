import SwiftUI

/// The You tab: the couple at the top, then a menu rather than a control panel.
///
/// Every switch lives one push away on its own screen, so this stays short enough
/// to scan. The account actions are on the profile screen, and each one only opens
/// a centered confirmation, so nothing important happens on a stray tap.
struct SettingsView: View {
    @State private var viewModel: SettingsViewModel
    let currentUserID: UUID?
    let currentDisplayName: String?
    let currentCustomProfilePhotoAssetID: UUID?
    let currentProviderProfilePhotoAssetID: UUID?
    let partnerUserID: UUID?
    /// What this person calls their partner, for the nickname row. Copy takes `partnerName`.
    let partner: PartnerName?
    let partnerProfilePhotoAssetID: UUID?
    let relationshipStartedOn: String?
    let milestoneIsSaving: Bool
    let onSaveRelationshipStartedOn: (Date) async -> Bool
    /// Both partners' birthdays, side by side in the relationship section. Nil hides
    /// both rows.
    let coupleDates: CoupleDatesViewModel?
    let locationViewModel: LocationMapViewModel
    /// The partner's display name, so location/notification copy names the partner
    /// instead of saying "your partner".
    let partnerName: String
    /// What this person has without their partner's subscription, for the leave
    /// confirmation.
    let ownAccess: OwnAccess
    /// Called after the couple is successfully unpaired, so the root can re-resolve
    /// access and move the user back to the unpaired flow.
    let onLeftRelationship: () -> Void
    /// Called to sign out on this device. The root ends the session and returns to
    /// the sign-in flow.
    let onLogout: () -> Void
    /// Routed through RootView so paired deletion shares the normal auth/session
    /// teardown and local privacy cleanup path.
    let onDeleteAccount: () -> Void
    /// True while the root signs out, so the log-out row shows progress.
    let isLoggingOut: Bool
    let onUpdateProfile: @MainActor @Sendable (String, AuthProfilePhotoUpdate) async -> Bool
    let onPurchasesRestored: @MainActor @Sendable () async -> Void
    /// The row for this person's mark in the board games.
    let markRow: SettingsMarkRow?
    private let problemReports: ProblemReportViewModel
    private let privacySafetyService: (any PrivacySafetyServicing)?
    private let privacyOperationProvider: (any SyncClientOperationProviding)?
    private let adminGateway: (any AdminGateway)?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.scenePhase) private var scenePhase
    /// A screen opened from a photo in the couple header.
    @State private var headerDestination: HeaderDestination?

    /// Lives here rather than on the profile screen, so a save keeps its state
    /// and still reports back after the user leaves that screen.
    @State private var profileEditor = ProfileEditorViewModel()
    /// Owned here for the same reason: a nickname save still reports after the screen closes.
    @State private var nicknameEditor: PartnerNicknameEditorModel
    /// Lives here, like the profile editor, so a link that is running keeps its state
    /// while the profile screen redraws. Nil when there is no Apple or Google
    /// account to manage, and the profile screen then hides the sign-in methods.
    @State private var signInMethods: SignInMethodsViewModel?
    /// Decides whether the Admin row shows. The server checks again on every admin call.
    @State private var adminAccess: AdminAccessModel
    @AccessibilityFocusState(for: .voiceOver) private var readsPresence: Bool
    @AccessibilityFocusState(for: .voiceOver) private var readsDecoration: Bool
    @Environment(YouPage.self) private var youPage: YouPage?
    @State private var isDecorationOutlined = false

    @MainActor
    init(
        viewModel: SettingsViewModel? = nil,
        currentUserID: UUID? = nil,
        currentDisplayName: String? = nil,
        currentCustomProfilePhotoAssetID: UUID? = nil,
        currentProviderProfilePhotoAssetID: UUID? = nil,
        partnerUserID: UUID? = nil,
        partner: PartnerName? = nil,
        partnerProfilePhotoAssetID: UUID? = nil,
        relationshipStartedOn: String? = nil,
        milestoneIsSaving: Bool = false,
        onSaveRelationshipStartedOn: @escaping (Date) async -> Bool = { _ in false },
        coupleDates: CoupleDatesViewModel? = nil,
        locationViewModel: LocationMapViewModel,
        partnerName: String,
        ownAccess: OwnAccess,
        onLeftRelationship: @escaping () -> Void = {},
        onLogout: @escaping () -> Void = {},
        onDeleteAccount: @escaping () -> Void = {},
        isLoggingOut: Bool = false,
        onUpdateProfile: @escaping @MainActor @Sendable (String, AuthProfilePhotoUpdate) async -> Bool =
            { _, _ in false },
        onPurchasesRestored: @escaping @MainActor @Sendable () async -> Void = {},
        markRow: SettingsMarkRow? = nil,
        problemReports: ProblemReportViewModel,
        privacySafetyService: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault(),
        privacyOperationProvider: (any SyncClientOperationProviding)? = nil
    ) {
        let adminGateway = AdminGatewayFactory.makeDefault()
        self.currentUserID = currentUserID
        self.currentDisplayName = currentDisplayName
        self.currentCustomProfilePhotoAssetID = currentCustomProfilePhotoAssetID
        self.currentProviderProfilePhotoAssetID = currentProviderProfilePhotoAssetID
        self.partnerUserID = partnerUserID
        self.partner = partner
        self.partnerProfilePhotoAssetID = partnerProfilePhotoAssetID
        self.relationshipStartedOn = relationshipStartedOn
        self.milestoneIsSaving = milestoneIsSaving
        self.onSaveRelationshipStartedOn = onSaveRelationshipStartedOn
        self.coupleDates = coupleDates
        self.locationViewModel = locationViewModel
        self.partnerName = partnerName
        self.ownAccess = ownAccess
        self.onLeftRelationship = onLeftRelationship
        self.onLogout = onLogout
        self.onDeleteAccount = onDeleteAccount
        self.isLoggingOut = isLoggingOut
        self.onUpdateProfile = onUpdateProfile
        self.onPurchasesRestored = onPurchasesRestored
        self.markRow = markRow
        self.problemReports = problemReports
        self.privacySafetyService = privacySafetyService
        _signInMethods = State(initialValue: SignInMethodsViewModelFactory.makeDefault())
        self.privacyOperationProvider = privacyOperationProvider
        self.adminGateway = adminGateway
        _adminAccess = State(initialValue: AdminAccessModel(gateway: adminGateway))
        _nicknameEditor = State(
            initialValue: PartnerNicknameEditorModel(gateway: PartnerNicknameGatewayFactory.makeDefault())
        )
        _viewModel = State(
            initialValue: viewModel ?? SettingsViewModel(userID: currentUserID?.uuidString)
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            menu
                .task(id: viewModel.isShowingPresence) { await showPresence(proxy) }
                .task { await showDecoration(proxy) }
        }
    }

    /// Outlines the decorations for someone who came from "Decorate your profile photo" on Us.
    private func showDecoration(_ proxy: ScrollViewProxy) async {
        guard youPage?.takeLeadToDecoration() == true else { return }
        await FirstStepsLanding.nextLayout()
        proxy.scrollTo(AvatarDecorationSettingsRow.scrollID)
        readsDecoration = true
        isDecorationOutlined = true
        try? await Task.sleep(for: YouOutline.duration)
        isDecorationOutlined = false
    }

    /// Goes to "Show when I'm here".
    private func showPresence(_ proxy: ScrollViewProxy) async {
        guard viewModel.isShowingPresence else { return }
        await FirstStepsLanding.nextLayout()
        proxy.scrollTo(PresenceSettingsRow.scrollID, anchor: .center)
        readsPresence = true
        viewModel.isShowingPresence = false
    }

    private var menu: some View {
        List {
            Section {
                coupleHeader
            }
            Group {
                youSection
                relationshipSection
                appSection
                AdminSettingsSection(access: adminAccess, gateway: adminGateway)
                SettingsSubscriptionHelpSection(
                    viewModel: viewModel,
                    onPurchasesRestored: onPurchasesRestored,
                    problemReports: problemReports
                )
            }
            .paeoniaRowBackground()
        }
        .listStyle(.insetGrouped)
        .paeoniaGroupedList(showsTabBackdrop: true)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // A reply push opens Report a problem over the You tab.
        .navigationDestination(isPresented: $viewModel.isShowingProblemReports) {
            ProblemReportView(viewModel: problemReports)
                .analyticsScreen("problem_report")
        }
        .navigationDestination(item: $headerDestination) { destination in
            switch destination {
            case .profile:
                profileScreen
            case .partnerNickname:
                PartnerNicknameSettingsRow.destination(editor: nicknameEditor, partner: partner)
            }
        }
        .task {
            await adminAccess.refresh()
        }
        // Runs when the menu appears and again when the app becomes active, because
        // the person may come back from iOS Settings with notifications turned on.
        .task(id: scenePhase) {
            if scenePhase == .active {
                await viewModel.refreshSystemNotificationStatus()
            }
        }
        // For the Subscription row. Opening another screen cancels a running read
        // and leaves it failed, so the menu reads again until one has loaded.
        .task {
            if case .loaded = viewModel.subscriptionDetailsState {
                return
            }
            await viewModel.loadSubscriptionDetails()
        }
        // This view stays alive under the screens pushed on it, so a partner's plan
        // change reaches the Subscription row and the Subscription screen.
        .task {
            await viewModel.observeSubscriptionDetails()
        }
        // The notices come from screens pushed on top of this one, but this view
        // owns the view model and stays alive underneath them, so the banner keeps
        // working from here.
        .onChange(of: viewModel.notice) { _, notice in
            guard let notice else {
                return
            }
            showBanner(for: notice)
            viewModel.dismissNotice()
        }
        .onChange(of: profileEditor.event) { _, event in
            guard let event else {
                return
            }
            showBanner(for: event)
            profileEditor.consumeEvent()
        }
        .onChange(of: nicknameEditor.event) { _, event in
            guard let event else {
                return
            }
            bannerCenter.show(event.banner, for: .partnerContent)
            nicknameEditor.consumeEvent()
        }
    }
}

// MARK: - Menu

private enum HeaderDestination: Hashable, Identifiable {
    case profile
    case partnerNickname

    var id: Self { self }
}

extension SettingsView {
    /// Sits on the plum background instead of in a card, so it reads as the top of
    /// the page rather than a row.
    private var coupleHeader: some View {
        SettingsCoupleHeader(
            currentName: currentDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationYouName),
            currentProfilePhotoAssetID: currentCustomProfilePhotoAssetID ?? currentProviderProfilePhotoAssetID,
            partnerName: partnerName,
            partnerProfilePhotoAssetID: partnerProfilePhotoAssetID,
            relationshipStartedOn: relationshipStartedOn,
            onOpenProfile: { headerDestination = .profile },
            onOpenPartner: partner == nil ? nil : { headerDestination = .partnerNickname }
        )
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    @ViewBuilder
    private var youSection: some View {
        Section {
            profileRow
            AvatarDecorationSettingsRow(
                name: profileRowName,
                photoAssetID: currentCustomProfilePhotoAssetID ?? currentProviderProfilePhotoAssetID,
                isOutlined: isDecorationOutlined
            )
            .accessibilityFocused($readsDecoration)
            markRow
        } header: {
            Text(.settingsSectionYou)
        }

        Section {
            EncryptionSettingsRow()
            AppLockSettingsRow()

            // Reporting can end the relationship. It stays inside Privacy and safety.
            NavigationLink {
                PrivacySafetyView(
                    partnerUserID: partnerUserID,
                    partnerName: partnerName,
                    service: privacySafetyService,
                    operationProvider: privacyOperationProvider,
                    onReportedAndLeft: onLeftRelationship
                )
                .analyticsScreen("privacy_safety")
            } label: {
                SettingsMenuLabel(.privacySafetyTitle, systemImage: "checkmark.shield.fill")
            }
            .accessibilityIdentifier("settings.privacy")
        }
    }

    /// Name and photo are edited on the screen behind this row, above the account
    /// actions. Those are serious enough to sit one deliberate step away instead
    /// of on the menu. Your photo in the couple header opens the same screen.
    private var profileRow: some View {
        NavigationLink {
            profileScreen
        } label: {
            SettingsMenuLabel(.settingsProfileSectionTitle, systemImage: "person.fill")
        }
        .accessibilityIdentifier("settings.profile")
    }

    private var profileScreen: some View {
        ProfileSettingsView(
            editor: profileEditor,
            savedDisplayName: currentDisplayName,
            customProfilePhotoAssetID: currentCustomProfilePhotoAssetID,
            providerProfilePhotoAssetID: currentProviderProfilePhotoAssetID,
            onSave: onUpdateProfile,
            signInMethods: signInMethods,
            accountSection: SettingsAccountSection(
                viewModel: viewModel,
                partnerName: partnerName,
                ownAccess: ownAccess,
                onLeftRelationship: onLeftRelationship,
                onLogout: onLogout,
                onDeleteAccount: onDeleteAccount,
                isLoggingOut: isLoggingOut
            )
        )
        .analyticsScreen("settings_profile")
    }

    private var profileRowName: String {
        currentDisplayName?.trimmedNonEmpty ?? String(localized: .settingsProfileFallbackName)
    }

    private func birthdayRow(for userID: UUID?) -> BirthdaySettingsRow? {
        guard let userID, let coupleDates else { return nil }
        return BirthdaySettingsRow(
            userID: userID,
            coupleDates: coupleDates,
            names: CoupleDateNames(currentUserID: currentUserID, partnerUserID: partnerUserID, partnerName: partnerName)
        )
    }

    private var relationshipSection: some View {
        SettingsRelationshipSection(
            nicknameRow: partner.map { PartnerNicknameSettingsRow(editor: nicknameEditor, partner: $0) },
            relationshipDateRow: RelationshipDateSettingsRow(
                relationshipStartedOn: relationshipStartedOn,
                isSaving: milestoneIsSaving,
                onSave: onSaveRelationshipStartedOn
            ),
            yourBirthdayRow: birthdayRow(for: currentUserID),
            partnerBirthdayRow: birthdayRow(for: partnerUserID),
            locationViewModel: locationViewModel,
            partnerName: partnerName,
            presenceFocus: $readsPresence,
            contactRow: partnerUserID.map {
                PartnerContactSettingsRow(
                    partner: PartnerContact.Partner(
                        userID: $0, name: partnerName, photoAssetID: partnerProfilePhotoAssetID))
            }
        )
    }

    private var appSection: some View {
        Section {
            NavigationLink {
                NotificationSettingsView(viewModel: viewModel, partnerName: partnerName)
                    .analyticsScreen("settings_notifications")
            } label: {
                SettingsMenuLabel(
                    .settingsNotificationsSectionTitle,
                    systemImage: "bell.fill",
                    value: notificationsValue
                )
            }

            SoundSettingsRow()

            AccessibilitySettingsRow()
        } header: {
            Text(.settingsSectionApp)
        }
    }

    /// Says Off only when iOS blocks notifications. With iOS allowing them the
    /// screen holds many separate switches, so one word could not describe them.
    private var notificationsValue: Text? {
        viewModel.systemNotificationPermission == .allowed ? nil : Text(.settingsValueOff)
    }
}

// MARK: - Notices

extension SettingsView {
    private func showBanner(for event: ProfileEditorViewModel.Event) {
        switch event {
        case .saved:
            bannerCenter.show(
                .info(
                    title: String(localized: .settingsProfileSavedTitle),
                    message: String(localized: .settingsProfileSavedMessage(partnerName)),
                    systemImage: "person.crop.circle.fill"
                ), for: .partnerContent
            )
        case .saveFailed:
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsProfileSaveFailedTitle),
                    message: String(localized: .settingsProfileSaveFailedMessage)
                )
            )
        case .photoLoadFailed:
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsProfilePhotoLoadFailedTitle),
                    message: String(localized: .settingsProfilePhotoLoadFailedMessage)
                )
            )
        }
    }

    private func showBanner(for notice: SettingsViewModel.Notice) {
        switch notice {
        case let .saveFailed(setting):
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsNotificationsSaveErrorTitle),
                    message: String(localized: .settingsNotificationsSaveErrorMessage)
                ),
                for: .notificationSetting(setting)
            )
        case .leaveFailed:
            bannerCenter.show(.error(message: String(localized: .pairingUnpairFailed)), for: .leaveRelationship)
        case .purchasesRestored:
            bannerCenter.show(
                .info(
                    title: String(localized: .settingsPurchasesRestoredTitle),
                    message: String(localized: .settingsPurchasesRestoredMessage), systemImage: "arrow.clockwise"
                )
            )
        case .noPurchasesToRestore:
            bannerCenter.show(
                .info(
                    title: String(localized: .settingsPurchasesNoneTitle),
                    message: String(localized: .settingsPurchasesNoneMessage), systemImage: "arrow.clockwise"
                )
            )
        case let .restorePurchasesFailed(failure):
            bannerCenter.show(.error(
                title: String(localized: .settingsPurchasesFailedTitle),
                message: String(localized: failure.restorePurchasesMessage),
                timing: .forFailure(failure)
            ))
        case .purchaseLinkedToAnotherAccount:
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsPurchasesLinkedElsewhereTitle),
                    message: String(localized: .settingsPurchasesLinkedElsewhereMessage),
                    timing: .untilDismissed
                )
            )
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView(
            locationViewModel: LocationMapViewModel(), partnerName: "Oda", ownAccess: .appStoreSubscription,
            problemReports: ProblemReportViewModel()
        )
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}

private extension PaeoniaFailure {
    /// Only a phone without a connection is told to check it.
    var restorePurchasesMessage: LocalizedStringResource {
        self == .offline ? .commonOfflineMessage : .commonActionFailedMessage
    }
}
