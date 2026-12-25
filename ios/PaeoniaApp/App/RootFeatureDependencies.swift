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
    var partnerStatusModel: PartnerStatusModel?
    var settingsPrivacyService: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault()
    var settingsPrivacyOperationProvider: (any SyncClientOperationProviding)?
    var widgetDrawingViewModel: WidgetDrawingViewModel?
    var widgetHistoryViewModel: WidgetDrawingHistoryViewModel?
    var widgetHistoryThumbnailLoader: (any WidgetRevisionThumbnailLoading)?
    var partnerPresenceModel: PartnerPresenceModel?
    var topicsViewModel: TopicsViewModel?
    var reactionStore: ReactionStore?
    var waitingLetterModel: WaitingLetterModel?
}
