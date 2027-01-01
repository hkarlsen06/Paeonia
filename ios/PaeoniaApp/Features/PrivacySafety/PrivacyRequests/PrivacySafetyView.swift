import SwiftUI

struct PrivacySafetyView: View {
    /// Nil when the user has no partner. Data requests still work, and the
    /// report section is hidden.
    let partnerUserID: UUID?
    let partnerName: String
    let onReportedAndLeft: () -> Void

    private let service: (any PrivacySafetyServicing)?
    private let operationProvider: (any SyncClientOperationProviding)?
    @State private var viewModel: PrivacySafetyViewModel
    @State private var dataExport: DataExportViewModel
    @State private var isShowingCorrectionRequest = false
    /// Missing in previews and tests, which then hide the usage switch.
    @Environment(UsageSharingModel.self) private var usageSharing: UsageSharingModel?
    /// Missing outside the paired tabs, which then hide the private topics switch.
    @Environment(TopicsViewModel.self) private var topics: TopicsViewModel?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    init(
        partnerUserID: UUID?,
        partnerName: String,
        service: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault(),
        dataExportService: DataExportService? = DataExportServiceFactory.makeDefault(),
        operationProvider: (any SyncClientOperationProviding)? = nil,
        onReportedAndLeft: @escaping () -> Void = {}
    ) {
        self.partnerUserID = partnerUserID
        self.partnerName = partnerName
        self.service = service
        self.operationProvider = operationProvider
        self.onReportedAndLeft = onReportedAndLeft
        _viewModel = State(initialValue: PrivacySafetyViewModel(service: service))
        _dataExport = State(initialValue: DataExportViewModel(service: dataExportService))
    }

    var body: some View {
        PaeoniaReadableScroll(alignment: .leading) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                privacyRequestsSection

                if let usageSharing, PaeoniaAnalytics.isAvailable, usageSharing.userID != nil {
                    usageSection(usageSharing)
                }

                if let topics, !topics.privateTopics.isEmpty {
                    PrivateTopicsConsentSection(topics: topics)
                }

                if let partnerUserID {
                    safetySection(partnerUserID: partnerUserID)
                }
            }
            .padding(.top, PaeoniaSpacing.screenTopSpacing)
            .padding(.bottom, PaeoniaSpacing.space40)
            // The download card changes height between phases. Animating here moves
            // the card's edge and the sections below with its content.
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: dataExport.phase.withoutProgress)
        }
        .toggleStyle(.described)
        .background(.paeoniaBackgroundPrimary)
        .navigationTitle(Text(.privacySafetyTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.load()
        }
        .task {
            await viewModel.observe()
        }
        .refreshable {
            async let requests: Void = viewModel.load()
            async let export: Void = dataExport.load()
            _ = await (requests, export)
        }
        .privacyRequestBanners(viewModel, center: bannerCenter)
        .sheet(isPresented: $isShowingCorrectionRequest) {
            PrivacyCorrectionRequestView(viewModel: viewModel)
        }
    }

    private var privacyRequestsSection: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            sectionHeader(.privacySafetyRequestsSectionTitle)

            PaeoniaCard(padding: 0, surface: .raised) {
                VStack(spacing: 0) {
                    DataExportSection(viewModel: dataExport)

                    Divider()
                        .overlay(.paeoniaBorder)

                    PrivacyRequestRow(
                        kind: .correction,
                        latestRequest: viewModel.latestRequest(for: .correction),
                        isLoading: !viewModel.hasLoaded,
                        isSubmitting: viewModel.isSubmitting(.correction)
                    ) {
                        isShowingCorrectionRequest = true
                    }
                    .accessibilityIdentifier("privacy.correction.open")
                }
            }
        }
    }

    private func usageSection(_ usageSharing: UsageSharingModel) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            sectionHeader(.privacySafetyUsageSectionTitle)

            PaeoniaCard(surface: .raised) {
                UsageSharingToggle(usageSharing)
            }
        }
    }

    private func safetySection(partnerUserID: UUID) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            sectionHeader(.privacySafetySafetySectionTitle)

            PaeoniaCard(padding: 0, surface: .raised) {
                VStack(spacing: 0) {
                    // First, because talking to someone asks less of a person than reporting.
                    SafetyHelpRows()

                    Divider()
                        .overlay(.paeoniaBorder)

                    NavigationLink {
                        ReportAndLeaveView(
                            partnerUserID: partnerUserID,
                            partnerName: partnerName,
                            service: service,
                            operationProvider: operationProvider,
                            onReportedAndLeft: onReportedAndLeft
                        )
                    } label: {
                        PaeoniaDisclosureRow(
                            title: .privacySafetyReportTitle(partnerName),
                            message: .privacySafetyReportDescription(partnerName),
                            systemImage: "exclamationmark.shield",
                            iconTint: .paeoniaDestructive
                        )
                    }
                    .buttonStyle(.paeoniaPressableRow)
                }
            }
        }
    }

    private func sectionHeader(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .font(PaeoniaTypography.sectionTitle)
            .foregroundStyle(.paeoniaTextSecondary)
            .accessibilityAddTraits(.isHeader)
            .paeoniaLabelInset()
    }
}

extension View {
    func privacyRequestBanners(_ model: PrivacySafetyViewModel, center: PaeoniaBannerCenter) -> some View {
        onChange(of: model.loadState) { _, state in
            if state == .loaded { center.dismiss(for: .privacyRequestsLoad) }
        }
        .onChange(of: model.notice) { _, notice in
            guard let notice else { return }
            center.show(notice.banner, for: notice == .loadFailed ? .privacyRequestsLoad : nil)
            model.dismissNotice()
        }
    }
}

extension PrivacySafetyViewModel.Notice {
    /// The banner for a notice. Privacy and safety and the paywall's privacy
    /// settings both send correction requests, and both show these.
    var banner: PaeoniaBannerContent {
        switch self {
        case .loadFailed:
            .error(
                title: String(localized: .privacySafetyLoadFailedTitle),
                message: String(localized: .privacySafetyLoadFailedMessage)
            )
        case .requestSubmitted:
            .info(
                title: String(localized: .privacySafetyRequestSubmittedTitle),
                message: String(localized: .privacySafetyRequestSubmittedMessage),
                systemImage: "checkmark.shield.fill"
            )
        case .requestAlreadyActive:
            .info(
                message: String(localized: .privacySafetyRequestActiveMessage),
                systemImage: "clock.fill"
            )
        case let .requestFailed(failure):
            // Only a phone without a connection is told to check it.
            .error(
                title: String(localized: .privacySafetyRequestFailedTitle),
                message: String(localized: failure == .offline
                    ? .privacySafetyRequestFailedMessage : .commonActionFailedMessage),
                timing: failure == .offline
                    ? .offlineThen(String(localized: .commonActionFailedMessage))
                    : .untilDismissed
            )
        case .correctionDetailsRequired:
            .error(
                title: String(localized: .privacySafetyCorrectionDetailsRequiredTitle),
                message: String(localized: .privacySafetyCorrectionDetailsRequiredMessage)
            )
        }
    }
}

#Preview {
    NavigationStack {
        PrivacySafetyView(
            partnerUserID: UUID(),
            partnerName: "Oda",
            service: nil,
            dataExportService: nil
        )
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
