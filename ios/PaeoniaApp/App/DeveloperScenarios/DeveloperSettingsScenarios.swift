#if DEBUG
  import SwiftUI

  @MainActor
  struct DeveloperSettingsScenarioView: View {
    let scenario: DeveloperScenario
    /// Privacy and safety shows the Flirt switch from the topics, here with a yes given.
    @State private var topics = DeveloperTopicsFixture.viewModel(consented: true)
    @State private var problemReports = ProblemReportViewModel()
    @State private var editors = SettingsEditors()
    @State private var settings: SettingsViewModel
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    init(scenario: DeveloperScenario) {
      self.scenario = scenario
      _settings = State(initialValue: Self.settingsViewModel(for: scenario))
    }

    var body: some View {
      switch scenario {
      case .notificationPrimer:
        PushPermissionPrimerView(
          ask: .afterSharing,
          partnerName: "Robin",
          onEnable: {},
          onNotNow: {}
        )
      case .locationPrimer:
        // As a sheet, as the app shows it, so a screenshot shows whether it fits.
        Color.paeoniaBackgroundPrimary
          .sheet(isPresented: .constant(true)) {
            LocationSharingPrimerView(partnerName: "Robin", onShare: {}, onNotNow: {})
          }
      case .contactPrimer:
        // As a sheet, as the app shows it, so a screenshot shows whether it fits.
        Color.paeoniaBackgroundPrimary
          .sheet(isPresented: .constant(true)) {
            PartnerContactPrimerView(
              partnerName: "Robin", partnerPhotoAssetID: nil, onPick: {}, onAdd: {}, onNotNow: {})
          }
      case .privacySafety:
        NavigationStack {
          PrivacySafetyView(
            partnerUserID: DeveloperScenarioFixture.partnerUserID,
            partnerName: "Robin",
            service: nil,
            dataExportService: nil,
            operationProvider: DeveloperScenarioOperationProvider()
          )
        }
        .environment(topics)
        .task {
          await topics.configure(
            currentUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID
          )
        }
      case .licences:
        NavigationStack {
          LicencesView()
        }
      case .reportAndLeave:
        NavigationStack {
          ReportAndLeaveView(
            partnerUserID: DeveloperScenarioFixture.partnerUserID,
            partnerName: "Robin",
            service: nil,
            operationProvider: DeveloperScenarioOperationProvider()
          )
        }
      default:
        NavigationStack {
          SettingsView(
            viewModel: settings,
            currentUserID: DeveloperScenarioFixture.currentUserID,
            currentDisplayName: "Alex",
            partnerUserID: DeveloperScenarioFixture.partnerUserID,
            partner: PartnerName(accountName: "Robin", nickname: nil),
            relationshipStartedOn: "2025-09-14",
            locationViewModel: locationViewModel,
            partnerName: "Robin",
            ownAccess: partnerPays ? .nothing : .appStoreSubscription,
            editors: editors,
            problemReports: problemReports,
            privacySafetyService: nil,
            privacyOperationProvider: DeveloperScenarioOperationProvider()
          )
        }
        .background {
          SettingsBannerObserver(
            viewModel: settings, editors: editors, partnerName: "Robin", bannerCenter: bannerCenter)
        }
        .environment(\.encryptionAccountPreview, DeveloperEncryptionFixture(.ready).state)
      }
    }

    private static func settingsViewModel(for scenario: DeveloperScenario) -> SettingsViewModel {
      let partnerPays = scenario == .settingsPartnerPays
      return SettingsViewModel(
        preferences: DeveloperNotificationPreferences(),
        authorization: DeveloperScenarioPushAuthorization(
          denied: scenario == .settingsNotificationsDenied
        ),
        pairingService: DeveloperScenarioPairingService(mode: .failing),
        operationProvider: DeveloperScenarioOperationProvider(),
        userID: DeveloperScenarioFixture.currentUserID.uuidString,
        storeKitService: DeveloperScenarioStoreKitService(isInFreeTrial: !partnerPays),
        loadAccessSnapshot: {
          partnerPays ? partnerPaysSnapshot : DeveloperScenarioFixture.subscriptionSnapshot
        }
      )
    }

    /// Robin's yearly subscription, so Alex has nothing of their own.
    private nonisolated static let partnerPaysSnapshot = RemoteAccessSnapshot(
      userEntitlement: nil,
      coupleEntitlement: RemoteCoupleEntitlement(
        coupleID: DeveloperScenarioFixture.coupleID,
        isEntitled: true,
        coveringUserID: DeveloperScenarioFixture.partnerUserID,
        source: "storekit",
        status: "active",
        productID: nil,
        billingPeriod: "yearly",
        currentPeriodEnd: DeveloperScenarioFixture.now.addingTimeInterval(200 * 86_400),
        updatedAt: DeveloperScenarioFixture.now
      ),
      relationshipState: nil
    )

    /// Robin's subscription covers Alex, who has none of their own.
    private var partnerPays: Bool {
      scenario == .settingsPartnerPays
    }

    private var locationViewModel: LocationMapViewModel {
      LocationMapViewModel(
        visibilityStore: InMemoryLocationVisibilityRepository(),
        ownLocationStore: InMemoryOwnLocationSnapshotRepository(),
        pendingOperationStore: InMemoryPendingSyncOperationRepository(),
        operationProvider: DeveloperScenarioOperationProvider(),
        locationCapture: DeveloperUnavailableLocationCapture()
      )
    }
  }

  extension SettingsViewModel {
    /// For the paired tabs. Us offers the partner's name in notifications while the setting is off.
    static func pairedScenario(for scenario: DeveloperScenario) -> SettingsViewModel {
      SettingsViewModel(
        preferences: DeveloperNotificationPreferences(namesPartner: scenario != .homePartnerName),
        authorization: DeveloperScenarioPushAuthorization(denied: false),
        pairingService: DeveloperScenarioPairingService(mode: .failing),
        operationProvider: DeveloperScenarioOperationProvider(),
        storeKitService: DeveloperScenarioStoreKitService(),
        loadAccessSnapshot: { DeveloperScenarioFixture.subscriptionSnapshot }
      )
    }
  }

  actor DeveloperNotificationPreferences: NotificationPreferencesProviding {
    private var preferences: NotificationPreferences

    init(namesPartner: Bool = false) {
      preferences = NotificationPreferences(partnerNameEnabled: namesPartner)
    }

    func loadNotificationPreferences() throws -> NotificationPreferences { preferences }

    func setNotificationPreference(_ kind: NotificationPreferenceKind, enabled: Bool) throws {
      preferences[kind] = enabled
    }

    func setQuestionTimeReminder(_ reminder: QuestionTimeReminder) throws {
      preferences.questionTime = reminder
    }
  }

  @MainActor
  private final class DeveloperUnavailableLocationCapture: ForegroundLocationCapturing {
    func captureCurrentLocation() throws -> LocationPoint {
      throw ForegroundLocationCaptureError.unavailable
    }
  }
#endif
