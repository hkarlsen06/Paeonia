import Foundation

/// Optional feature-level dependencies owned by the root composition boundary.
///
/// Production uses the empty value, so every feature creates its normal live
/// dependency. Debug local flows and focused integration tests inject deterministic
/// view models here while still rendering the production root and feature views.
struct RootFeatureDependencies {
    var paywallViewModel: PaywallViewModel?
    var paywallPresentationOverride: PaywallPresentationOverride?
    var pairingInviteViewModel: PairingInviteViewModel?
    var inviterFirstDayModel: InviterFirstDayModel?
    var pairingJoinViewModel: PairingJoinViewModel?
    var restoreRequestModel: RelationshipRestoreRequestModel?
    var dailyChallengeViewModel: DailyChallengeViewModel?
    var milestoneViewModel: RelationshipMilestoneViewModel?
    var memoriesViewModel: MemoriesViewModel?
    var gamesViewModel: GamesViewModel?
    var visitsViewModel: VisitsViewModel?
    var settingsViewModel: SettingsViewModel?
    var avatarStylingModel: AvatarStylingModel?
    var storiesViewModel: StoriesViewModel?
    var mailViewModel: MailViewModel?
    var recapViewModel: RecapViewModel?
    var homeMapTiles: HomeMapTileStatus?
    var settingsPrivacyService: (any PrivacySafetyServicing)?
    var settingsPrivacyOperationProvider: (any SyncClientOperationProviding)?
    var widgetDrawingViewModel: WidgetDrawingViewModel?
    var widgetHistoryViewModel: WidgetDrawingHistoryViewModel?
    var widgetHistoryThumbnailLoader: (any WidgetRevisionThumbnailLoading)?
    var partnerPresenceModel: PartnerPresenceModel?
    var partnerStatusModel: PartnerStatusModel?
    var topicsViewModel: TopicsViewModel?
    var reactionStore: ReactionStore?
    var waitingLetterModel: WaitingLetterModel?

    init(
        paywallViewModel: PaywallViewModel? = nil,
        paywallPresentationOverride: PaywallPresentationOverride? = nil,
        pairingInviteViewModel: PairingInviteViewModel? = nil,
        inviterFirstDayModel: InviterFirstDayModel? = nil,
        pairingJoinViewModel: PairingJoinViewModel? = nil,
        restoreRequestModel: RelationshipRestoreRequestModel? = nil,
        dailyChallengeViewModel: DailyChallengeViewModel? = nil,
        milestoneViewModel: RelationshipMilestoneViewModel? = nil,
        memoriesViewModel: MemoriesViewModel? = nil,
        gamesViewModel: GamesViewModel? = nil,
        visitsViewModel: VisitsViewModel? = nil,
        settingsViewModel: SettingsViewModel? = nil,
        avatarStylingModel: AvatarStylingModel? = nil,
        storiesViewModel: StoriesViewModel? = nil,
        mailViewModel: MailViewModel? = nil,
        recapViewModel: RecapViewModel? = nil,
        homeMapTiles: HomeMapTileStatus? = nil,
        partnerStatusModel: PartnerStatusModel? = nil,
        settingsPrivacyService: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault(),
        settingsPrivacyOperationProvider: (any SyncClientOperationProviding)? = nil,
        widgetDrawingViewModel: WidgetDrawingViewModel? = nil,
        widgetHistoryViewModel: WidgetDrawingHistoryViewModel? = nil,
        widgetHistoryThumbnailLoader: (any WidgetRevisionThumbnailLoading)? = nil,
        partnerPresenceModel: PartnerPresenceModel? = nil,
        topicsViewModel: TopicsViewModel? = nil,
        reactionStore: ReactionStore? = nil,
        waitingLetterModel: WaitingLetterModel? = nil
    ) {
        self.paywallViewModel = paywallViewModel
        self.paywallPresentationOverride = paywallPresentationOverride
        self.pairingInviteViewModel = pairingInviteViewModel
        self.inviterFirstDayModel = inviterFirstDayModel
        self.pairingJoinViewModel = pairingJoinViewModel
        self.restoreRequestModel = restoreRequestModel
        self.dailyChallengeViewModel = dailyChallengeViewModel
        self.milestoneViewModel = milestoneViewModel
        self.memoriesViewModel = memoriesViewModel
        self.gamesViewModel = gamesViewModel
        self.visitsViewModel = visitsViewModel
        self.settingsViewModel = settingsViewModel
        self.avatarStylingModel = avatarStylingModel
        self.storiesViewModel = storiesViewModel
        self.mailViewModel = mailViewModel
        self.recapViewModel = recapViewModel
        self.homeMapTiles = homeMapTiles
        self.settingsPrivacyService = settingsPrivacyService
        self.settingsPrivacyOperationProvider = settingsPrivacyOperationProvider
        self.widgetDrawingViewModel = widgetDrawingViewModel
        self.widgetHistoryViewModel = widgetHistoryViewModel
        self.widgetHistoryThumbnailLoader = widgetHistoryThumbnailLoader
        self.partnerPresenceModel = partnerPresenceModel
        self.partnerStatusModel = partnerStatusModel
        self.topicsViewModel = topicsViewModel
        self.reactionStore = reactionStore
        self.waitingLetterModel = waitingLetterModel
    }
}
