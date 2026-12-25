#if DEBUG
  import SwiftUI

  struct DeveloperOnboardingScenarioView: View {
    let prefilled: Bool

    var body: some View {
      PaeoniaScreenFrame {
        onboarding
      }
    }

    private var onboarding: some View {
      AuthOnboardingView(
        session: AuthSession(
          id: DeveloperScenarioFixture.currentUserID.uuidString,
          provider: .development,
          displayName: prefilled ? "Alex" : nil,
          timeZoneID: nil,
          profilePhotoAssetID: nil,
          profileStatus: .needsOnboarding
        ),
        isWorking: false,
        onCompleteOnboarding: { _, _ in },
        onSignOut: {},
        onDeleteAccount: {}
      )
    }
  }

  /// The single-purpose screens after sign-in, in the root's frame.
  struct DeveloperSignedInNoticeScenarioView: View {
    let scenario: DeveloperScenario

    var body: some View {
      PaeoniaScreenFrame {
        switch scenario {
        case .onboardingUsage:
          // As a sheet, as the app shows it, so a screenshot shows whether it fits.
          Color.paeoniaBackgroundPrimary
            .sheet(isPresented: .constant(true)) {
              UsageSharingQuestionView { _ in }
            }
        case .relationshipEnded:
          RelationshipEndedNoticeView(
            isWorking: false,
            reportablePartner: ReportablePartner(
              id: DeveloperScenarioFixture.partnerUserID, name: "Robin", isFormer: true
            ),
            privacySafetyService: DeveloperScenarioPrivacySafetyService(),
            onAcknowledge: {}
          )
        case .accountClosed:
          AccountClosedView(isWorking: false, onSignOut: {}, onDeleteAccount: {})
        default:
          AuthDeletingAccountView()
        }
      }
    }
  }

  @MainActor
  struct DeveloperPairingScenarioView: View {
    let scenario: DeveloperScenario

    var body: some View {
      switch scenario {
      case .pairingJoin, .pairingJoinRefused:
        PairingCodeEntrySheet(
          title: .welcomeInviteCodeTitle,
          submitTitle: .welcomeInviteCodeContinue,
          submission: scenario == .pairingJoinRefused ? refusingSubmission : PairingCodeSubmission(accept: { _ in })
        )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.paeoniaBackgroundPrimary)
      case .pairingJoinPartner, .pairingJoinExpired, .pairingSafetyWarning, .pairingJoinRestore,
        .pairingJoinRestoreWaiting:
        DeveloperJoinScenarioView(mode: joinMode)
      case .pairingRestoreRequest:
        PaeoniaScreenFrame {
          RelationshipRestoreRequestView(
            request: RemoteRestoreRequest(
              inviteID: DeveloperLocalFlowIDs.pairID,
              partnerUserID: DeveloperScenarioFixture.partnerUserID,
              partnerName: "Robin",
              partnerProfilePhotoAssetID: DeveloperAvatarFixture.partnerPhoto,
              requestedAt: DeveloperScenarioFixture.now
            ),
            session: DeveloperScenarioFixture.photoSession,
            model: RelationshipRestoreRequestModel(
              service: DeveloperScenarioPairingService(mode: .ready),
              operationProvider: DeveloperScenarioOperationProvider()
            ),
            onAnswered: {}
          )
        }
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
      case .pairingCelebration, .pairingCelebrationSettled:
        PairingCelebrationView(
          currentDisplayName: "Alex",
          partnerDisplayName: "Robin",
          playsIntro: scenario == .pairingCelebration
        )
        .contentMargins(for: .container, edges: .horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaBackgroundPrimary)
      default:
        PaeoniaScreenFrame {
          PairingInviteView(
            session: DeveloperScenarioFixture.completeSession,
            viewModel: inviteViewModel,
            firstDayModel: DeveloperInviterFixture.firstDayModel(answered: false),
            showsManageSubscription: true,
            joinCodeSubmission: PairingCodeSubmission(accept: { _ in }),
            onRefreshAccess: {},
            onSignOut: {},
            onDeleteAccount: {}
          )
        }
        .environment(\.encryptionAccountPreview, DeveloperEncryptionFixture(.ready, comparison: nil).state)
      }
    }

    /// Turns every code down after a moment, like a server that does not know it.
    private var refusingSubmission: PairingCodeSubmission {
      PairingCodeSubmission(
        check: { _ in
          try? await Task.sleep(for: .milliseconds(600))
          return false
        },
        accept: { _ in }
      )
    }

    private var joinMode: DeveloperScenarioPairingService.Mode {
      switch scenario {
      case .pairingJoinExpired: .expired
      case .pairingSafetyWarning: .safetyWarning
      case .pairingJoinRestore: .restorable
      case .pairingJoinRestoreWaiting: .restoreWaiting
      default: .ready
      }
    }

    private var inviteViewModel: PairingInviteViewModel {
      let mode: DeveloperScenarioPairingService.Mode =
        switch scenario {
        case .pairingInviteReady: .ready
        case .pairingInviteExpired: .expired
        default: .failing
        }
      return PairingInviteViewModel(
        userID: DeveloperScenarioFixture.currentUserID.uuidString,
        pairingService: DeveloperScenarioPairingService(mode: mode),
        operationProvider: DeveloperScenarioOperationProvider(),
        inviteStore: DeveloperScenarioInviteStore(invite: cachedInvite),
        now: { DeveloperScenarioFixture.now }
      )
    }

    private var cachedInvite: PairingInvite? {
      guard scenario == .pairingInviteExpired,
        let joinURL = URL(string: "https://paeonia.no/join/OLD126")
      else { return nil }
      return PairingInvite(
        id: UUID(),
        code: "OLD126",
        joinURL: joinURL,
        expiresAt: DeveloperScenarioFixture.now.addingTimeInterval(-60)
      )
    }
  }

  /// The join screen in place of the paywall, with a local partner code.
  private struct DeveloperJoinScenarioView: View {
    @State private var viewModel: PairingJoinViewModel
    @State private var invite = PendingJoinInvite(code: "LOVE26")

    init(mode: DeveloperScenarioPairingService.Mode) {
      _viewModel = State(
        initialValue: PairingJoinViewModel(
          pairingService: DeveloperScenarioPairingService(mode: mode),
          operationProvider: DeveloperScenarioOperationProvider()
        )
      )
    }

    var body: some View {
      PaeoniaScreenFrame {
        PairingJoinView(
          viewModel: viewModel,
          invite: invite,
          session: DeveloperScenarioFixture.photoSession,
          replacesPaywall: true,
          joinCodeSubmission: PairingCodeSubmission(accept: { _ in }),
          onAccepted: {},
          onRefused: { invite = $0 },
          onForgetCode: {},
          onSignOut: {},
          onDeleteAccount: {}
        )
      }
      .environment(\.profilePhotoImageProvider, DeveloperJoinPhotoProvider())
    }
  }

  /// Alex's photo by its asset, and Robin's for the invite preview, which has no asset.
  private nonisolated struct DeveloperJoinPhotoProvider: ProfilePhotoImageProviding {
    // swiftlint:disable:next async_without_await
    func profilePhotoData(for mediaAssetID: UUID?, ownerID _: UUID?) async -> Data? {
      DeveloperAvatarFixture.photoData(for: mediaAssetID ?? DeveloperAvatarFixture.partnerPhoto)
    }
  }

  /// Location sharing that is on until the paywall's privacy settings turn it off.
  actor DeveloperScenarioLocationSharingGateway: PaywallLocationSharingGateway {
    private var isEnabled = true

    func ownLocationSharing() -> OwnLocationSharing? {
      OwnLocationSharing(coupleID: DeveloperScenarioFixture.coupleID, isEnabled: isEnabled)
    }

    func turnOffLocationSharing(coupleID _: UUID, operation _: SyncClientOperation) {
      isEnabled = false
    }
  }

  actor DeveloperScenarioPrivateTopicsGateway: PaywallPrivateTopicsGateway {
    private var consented = true

    func ownPrivateTopicsConsent() -> OwnPrivateTopicsConsent {
      OwnPrivateTopicsConsent(consented: consented, topics: [.init(titleEN: "Flirt", titleNB: "Flirt")])
    }

    func setPrivateTopicsConsent(_ consents: Bool, notice _: String) {
      consented = consents
    }
  }

  /// No correction request sent yet, and none goes out.
  struct DeveloperScenarioPrivacySafetyService: PrivacySafetyServicing {
    func loadPrivacyRequests() -> [PrivacyRequest] { [] }

    func submitPrivacyRequest(kind _: PrivacyRequestKind, requesterNote _: String?) throws
      -> PrivacyRequestSubmissionOutcome {
      throw URLError(.notConnectedToInternet)
    }

    func submitReportAndLeave(_: PrivacyReportSubmission) throws -> UUID {
      throw URLError(.notConnectedToInternet)
    }
  }

  struct DeveloperPaywallScenarioView: View {
    let scenario: DeveloperScenario
    var arrival: PaywallArrivalPlayer?

    private var hasTrial: Bool { scenario == .paywallTrial || scenario == .paywallDrawing }
    private var audience: PaywallAudience {
      switch scenario {
      case .paywallPaired: .paired(partnerName: "Robin", lapsedAccess: .partnerCovered)
      case .paywallPairedEnded: .paired(partnerName: "Robin", lapsedAccess: .subscriptionEnded)
      case .paywallPairedPaymentFailed: .paired(partnerName: "Robin", lapsedAccess: .paymentFailed)
      case .paywallDrawing: .unpairedWithDrawing
      default: .unpaired
      }
    }
    private var trial: PaeoniaFreeTrial? {
      hasTrial ? PaeoniaFreeTrial(value: 14, unit: .day) : nil
    }
    @State private var locationSharing = PaywallLocationSharingModel(
      gateway: DeveloperScenarioLocationSharingGateway(),
      operationProvider: DeveloperScenarioOperationProvider()
    )
    @State private var privateTopics = PaywallPrivateTopicsModel(gateway: DeveloperScenarioPrivateTopicsGateway())
    @State private var sharesUsage = true
    @State private var privacyRequests = PrivacySafetyViewModel(service: DeveloperScenarioPrivacySafetyService())

    var body: some View {
      if scenario == .paywallPrivacy {
        PaywallPrivacySheet(
          location: locationSharing,
          privateTopics: privateTopics,
          usageToggle: UsageSharingToggle(shares: $sharesUsage),
          privacyRequests: privacyRequests
        )
      } else if let arrival {
        offer.paywallArrivalStage(arrival)
      } else {
        offer
      }
    }

    private var offer: some View {
      PaeoniaScreenFrame {
        PaywallView(
          session: DeveloperScenarioFixture.completeSession,
          audience: audience,
          reportablePartner: audience.isPaired
            ? ReportablePartner(id: DeveloperScenarioFixture.partnerUserID, name: "Robin", isFormer: false) : nil,
          arrival: arrival?.cue ?? .none,
          loadFirstDrawing: { UIImage(resource: .placeholderSketch) },
          onPurchaseConfirmed: {},
          joinCodeSubmission: PairingCodeSubmission(accept: { _ in }),
          onSignOut: {},
          onUnpaired: {},
          onDeleteAccount: {},
          viewModel: viewModel,
          presentationOverride: presentationOverride,
          locationSharingGateway: DeveloperScenarioLocationSharingGateway(),
          privateTopicsGateway: DeveloperScenarioPrivateTopicsGateway(),
          privacySafetyService: DeveloperScenarioPrivacySafetyService()
        )
      }
      .environment(
        \.encryptionAccountPreview,
        DeveloperEncryptionFixture(.ready, comparison: audience.isPaired ? .some(DeveloperEncryptionFixture.pair) : nil)
          .state
      )
    }

    private var viewModel: PaywallViewModel {
      PaywallViewModel(
        userID: DeveloperScenarioFixture.currentUserID.uuidString,
        storeKitService: DeveloperScenarioStoreKitService(
          blocksProductLoad: scenario == .paywallLoading
        ),
        pairingService: DeveloperScenarioPairingService(mode: .ready),
        operationProvider: DeveloperScenarioOperationProvider()
      )
    }

    private var presentationOverride: PaywallPresentationOverride? {
      guard scenario != .paywallLoading else { return nil }
      return PaywallPresentationOverride(
        presentation: { billingPeriod in
          PaywallPresentation(
            billingPeriod: billingPeriod,
            product: nil,
            freeTrial: trial,
            isPurchasing: false,
            isLoading: false,
            price: PaywallPrice(
              amount: billingPeriod == .monthly ? 49 : 399,
              format: .currency(code: "NOK")
            )
          )
        },
        purchaseIsEnabled: true,
        onPurchase: { true }
      )
    }
  }
#endif
