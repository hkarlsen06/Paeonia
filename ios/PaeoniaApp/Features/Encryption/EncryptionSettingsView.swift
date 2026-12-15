import SwiftUI

/// The You tab's row for encryption. It shows only once this device is set up,
/// because until then the gate covers the app, and it counts requests that wait here.
struct EncryptionSettingsRow: View {
    var access = EncryptionAccess.shared
    #if DEBUG
    @Environment(\.encryptionAccountPreview) private var preview
    #endif

    var body: some View {
        if isReady {
            NavigationLink {
                destination
                    .analyticsScreen("settings_encryption")
            } label: {
                SettingsMenuLabel(.encryptionSettingsRowTitle, systemImage: "key.fill")
            }
            .badge(waitingRequests)
            .accessibilityIdentifier("settings.encryption")
        }
    }

    private var isReady: Bool {
        #if DEBUG
        if let preview { return preview.phase == .ready }
        #endif
        return access.state.phase == .ready
    }

    private var waitingRequests: Int {
        #if DEBUG
        if let preview { return preview.requests.count }
        #endif
        return access.needsConnection ? 0 : access.state.requests.count
    }

    @ViewBuilder
    private var destination: some View {
        #if DEBUG
        if let preview {
            EncryptionSettingsView(model: .init(state: preview))
                .environment(\.encryptionCameraEnabled, false)
        } else {
            EncryptionSettingsScreen(access: access)
        }
        #else
        EncryptionSettingsScreen(access: access)
        #endif
    }
}

struct EncryptionSettingsScreen: View {
    let access: EncryptionAccess

    @State private var review: EncryptionUnconfirmedReview
    @Environment(PaeoniaBannerCenter.self) private var banners

    init(access: EncryptionAccess) {
        self.access = access
        _review = State(initialValue: EncryptionUnconfirmedReview(service: .live) {
            guard access.state.phase == .ready, !access.offersImport,
                  let identity = access.activeIdentity, access.userID == identity.userID else { return nil }
            return identity
        })
    }

    var body: some View {
        EncryptionSettingsView(model: EncryptionScreenModel(access: access), review: review)
            .task(id: review.identity) { await review.observe() }
            .onChange(of: review.failures) {
                banners.show(.error(message: String(localized: .commonActionFailedMessage)))
            }
            .encryptionIssueBanner(access.issue) { access.clearIssue() }
    }
}

/// Status first, then what waits for this person, then the settings grouped by
/// what they are about: the partner, earlier content, devices, a new device, and
/// what Paeonia can see.
struct EncryptionSettingsView: View {
    let model: EncryptionScreenModel
    var review: EncryptionUnconfirmedReview?

    @State private var openedRequest: EncryptionAccessState.Request?

    var body: some View {
        EncryptionSettingsGroups {
            EncryptionStatusSection(model: model)
        } content: {
            if !model.needsConnection {
                EncryptionRequestRows(model: model, opened: $openedRequest)
            }
            if let review {
                EncryptionUnconfirmedSection(review: review)
            }
            if model.needsConnection {
                offlineSection
            } else {
                if model.deferredSaveDevice != nil { EncryptionCloudSection(model: model) }
                partnerSection
                earlierSection
                devicesSection
                if model.deferredSaveDevice == nil { EncryptionCloudSection(model: model) }
            }
            aboutSection
        }
        .encryptionApprovalSheet(for: $openedRequest, model: model)
        .onChange(of: model.needsConnection) { _, offline in
            if offline { openedRequest = nil }
        }
        .navigationTitle(Text(.encryptionSettingsTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.perform(.refresh)
        }
        .accessibilityIdentifier("encryption.settings")
    }

    @ViewBuilder
    private var partnerSection: some View {
        let pair = model.state.checkedPair
        if pair != nil || model.state.canAskForEarlierHistory {
            Section {
                if let pair {
                    NavigationLink {
                        EncryptionPairCheck(pair: pair)
                            .id(pair.display)
                    } label: {
                        EncryptionRowLabel(.encryptionSettingsCheckAgain, accessory: .chevron)
                    }
                    .accessibilityIdentifier("encryption.settings.pairCode")
                }
                if model.state.canAskForEarlierHistory {
                    Button {
                        model.run(.request(.history))
                    } label: {
                        EncryptionRowLabel(
                            .encryptionHistoryAsk,
                            detail: .encryptionHistoryHint,
                            titleColor: .paeoniaAccentPrimary
                        )
                    }
                    .disabled(model.isWorking || model.needsConnection)
                    .accessibilityIdentifier("encryption.settings.history")
                }
            } header: {
                Text(.encryptionSettingsPartnerHeader)
            }
        }
    }

    @ViewBuilder
    private var earlierSection: some View {
        if model.state.earlierKey != nil || model.state.earlierContent != nil {
            Section {
                if let offer = model.state.earlierKey {
                    EncryptionEarlierKeyView(offer: offer, model: model)
                        .encryptionRowPadding()
                }
                if model.state.earlierContent != nil {
                    Button {
                        model.showImport()
                    } label: {
                        EncryptionRowLabel(
                            .encryptionEarlierRow,
                            detail: .encryptionEarlierRowDetail,
                            accessory: .chevron
                        )
                    }
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("encryption.settings.earlier")
                }
            } header: {
                Text(.encryptionSettingsEarlierHeader)
            }
        }
    }

    private var devicesSection: some View {
        Section {
            ForEach(model.state.devices.sorted(by: Self.currentFirst)) { device in
                deviceRow(device)
            }
            lostDeviceLink
        } header: {
            Text(.encryptionSettingsDevicesHeader)
        } footer: {
            Text(.encryptionSettingsDevicesFooter)
        }
    }

    private func deviceRow(_ device: EncryptionAccessState.Device) -> some View {
        EncryptionRowLabel(
            title: Text(device.current ? .encryptionSettingsDeviceCurrent : .encryptionSettingsDeviceOther),
            detail: device.added.map {
                Text(.encryptionSettingsDeviceAdded($0.formatted(date: .abbreviated, time: .omitted)))
            },
            value: Text(verbatim: String(device.id.uuidString.suffix(6)))
                .font(PaeoniaTypography.body.monospaced())
                .speechSpellsOutCharacters(),
            symbol: device.current ? currentDeviceSymbol : "ipad.and.iphone"
        )
        .accessibilityElement(children: .combine)
    }

    private var lostDeviceLink: some View {
        NavigationLink {
            EncryptionRemoveDevicesView(model: model)
        } label: {
            EncryptionRowLabel(.encryptionSettingsLostDeviceRow, accessory: .chevron)
        }
        .accessibilityIdentifier("encryption.settings.lostDevice")
    }

    /// Offline, the list can't be checked, but the ways back in still read the same.
    private var offlineSection: some View {
        Section {
            EncryptionRecoveryLink()
            lostDeviceLink
        } header: {
            Text(.encryptionSettingsNewDeviceHeader)
        }
    }

    private var aboutSection: some View {
        Section {
            NavigationLink {
                EncryptionPrivacyGuide()
            } label: {
                EncryptionRowLabel(.encryptionInfoTitle, accessory: .chevron)
            }
            .accessibilityIdentifier("encryption.settings.guide")
        } header: {
            Text(.encryptionSettingsAboutHeader)
        }
    }

    private var currentDeviceSymbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    private static func currentFirst(_ lhs: EncryptionAccessState.Device, _ rhs: EncryptionAccessState.Device) -> Bool {
        if lhs.current != rhs.current {
            return lhs.current
        }
        return (lhs.added ?? .distantPast) < (rhs.added ?? .distantPast)
    }
}

/// A person can end Paeonia access immediately, including while a theft claim
/// is pending. The replacement secret stays on this device until a separate save.
struct EncryptionRemoveDevicesView: View {
    let model: EncryptionScreenModel

    @State private var isConfirming = false

    var body: some View {
        EncryptionSettingsGroups {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                if !model.needsConnection {
                    EncryptionProgress(.devices, .first)
                }
                EncryptionHeader(
                    symbol: "iphone.slash",
                    tone: .attention,
                    title: .encryptionRemoveHeading,
                    titleFont: PaeoniaTypography.illustratedTitle
                )
            }
        } content: {
            if model.needsConnection {
                Section {
                    Text(.encryptionSettingsMissingCheck)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .encryptionRowPadding()
                }
            } else {
                removeSection
            }
            appleAccountSection
        }
        .navigationTitle(Text(.encryptionRemoveTitle))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.needsConnection) { _, offline in
            if offline { isConfirming = false }
        }
        .confirmRemovingDevices(isPresented: $isConfirming) {
            guard !model.needsConnection, !model.isWorking else { return }
            model.run(.rotate)
        }
    }

    private var removeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                EncryptionFact(symbol: "checkmark.circle", text: .encryptionRenewFactKeeps)
                EncryptionFact(symbol: "rectangle.portrait.and.arrow.right", text: .encryptionRenewFactAccess)
                EncryptionFact(symbol: "icloud.slash", text: .encryptionRenewFactLocalKey)
            }
            .encryptionRowPadding()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("encryption.remove.facts")

            Button(role: .destructive) {
                isConfirming = true
            } label: {
                HStack {
                    EncryptionRowLabel(.encryptionRemoveButton, titleColor: .paeoniaDestructive)
                    if model.activity == .removing {
                        ProgressView()
                            .padding(.trailing, PaeoniaSpacing.space16)
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("encryption.remove.rotate")
        }
    }

    private var appleAccountSection: some View {
        Section {
            EncryptionDisclosure(
                title: .encryptionRemoveStepsTitle, identifier: "encryption.remove.appleAccount.help"
            ) {
                EncryptionMissingDeviceHelp(showsLater: false)
                    .accessibilityIdentifier("encryption.remove.appleAccount.steps")
            }
            .encryptionRowPadding()
        }
    }
}

#if DEBUG
#Preview {
    var state = EncryptionAccessState()
    state.phase = .ready
    state.devices = [
        .init(id: UUID(), current: true, added: .now),
        .init(id: UUID(), current: false, added: .now.addingTimeInterval(-86_400 * 30)),
    ]
    state.requests = [.init(id: UUID(), scope: .released, expires: .now.addingTimeInterval(600))]
    return NavigationStack {
        EncryptionSettingsView(model: EncryptionScreenModel(state: state))
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}

#Preview("Lost device") {
    var state = EncryptionAccessState()
    state.phase = .ready
    return NavigationStack {
        EncryptionRemoveDevicesView(model: EncryptionScreenModel(state: state))
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
#endif
