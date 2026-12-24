import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The invite screen once its view model exists. `PairingInviteView` builds the view
/// model lazily and hands it over.
struct PairingInviteContent: View {
    let viewModel: PairingInviteViewModel
    /// The first question. Nil until the parent builds it.
    let firstDay: InviterFirstDayModel?
    /// Adds the button that opens Apple's subscription sheet to the footer.
    let showsManageSubscription: Bool
    let joinCodeSubmission: PairingCodeSubmission
    /// This person's name and photo, sealed into the invite for the join screen.
    let ownName: String?
    let ownPhotoAssetID: UUID?
    let onRefreshAccess: () -> Void
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// The letter to write while the invitation is out. Nil hides its row.
    @Environment(WaitingLetterModel.self) private var waitingLetter: WaitingLetterModel?
    #if DEBUG
    @Environment(\.invitationSampleScan) private var sampleScan
    #endif
    @State private var isConfirmingNewCode = false
    @State private var isEnteringCode = false
    @State private var prepared: (key: [UUID?], share: PairingInviteShare)?
    @State private var letterInvitation = WaitingLetterInvitation()
    @Namespace private var letterZoom

    private var shareKey: [UUID?] { [viewModel.invite?.id, EncryptionAccess.shared.activeIdentity?.deviceID] }

    private var share: PairingInviteShare {
        guard let prepared, prepared.key == shareKey else { return .preparing }
        return prepared.share
    }

    private var previewKey: [String?]? {
        guard share.privateURL != nil else { return nil }
        return shareKey.map { $0?.uuidString } + [ownName, ownPhotoAssetID?.uuidString]
    }

    private var shielded: Bool { isSceneCaptured || scenePhase == .background || AppLockModel.shared.isLocked }
    private var visibleURL: URL? { shielded ? nil : share.privateURL }

    /// Inviting comes first. The letter is offered once the invitation has been shared or copied, or
    /// when the person comes back to this screen, as someone who read the code out loud does. A
    /// letter with something in it is always here.
    private var offersLetter: Bool {
        guard let waitingLetter, waitingLetter.isReady else { return false }
        return letterInvitation.isOffered || viewModel.isReturning || waitingLetter.letter?.hasContent == true
    }

    var body: some View {
        content
            .task {
                await viewModel.loadInviteIfNeeded()
            }
            .onChange(of: viewModel.error) { _, error in
                showBanner(for: error)
            }
            .onChange(of: viewModel.invite?.id) {
                bannerCenter.dismiss(for: .pairingInvite)
            }
            .onChange(of: shareKey, initial: true) { prepareShare() }
            .task(id: previewKey) { await publishPreview(previewKey) }
            .onChange(of: scenePhase) { old, phase in
                if phase == .active {
                    refreshOnForeground()
                }
                if old == .background, viewModel.invite != nil { letterInvitation.isOffered = true }
            }
            .waitingLetterPaper(waitingLetter, letterInvitation, zoom: letterZoom)
            .onChange(of: waitingLetter?.isReady == true ? viewModel.invite?.expiresAt : nil, initial: true) { _, end in
                if let end { waitingLetter?.invitationRunsOut(at: end) }
            }
            .alert(
                Text(.pairingInviteNewCodeConfirmTitle),
                isPresented: $isConfirmingNewCode
            ) {
                Button(role: .destructive, action: replaceInviteCode) {
                    Text(.pairingInviteNewCodeButton)
                }

                Button(role: .cancel, action: {}) {
                    Text(.commonCancel)
                }
            } message: {
                Text(.pairingInviteNewCodeConfirmMessage)
            }
            .sheet(isPresented: $isEnteringCode) {
                PairingCodeEntrySheet(
                    title: .pairingCodeEntryTitle,
                    submitTitle: .pairingCodeEntrySubmit,
                    submission: joinCodeSubmission
                )
            }
    }

    // MARK: - Layout

    private var content: some View {
        ZStack {
            if !viewModel.isPresentationReady {
                // The spinner fades away as the invitation appears underneath.
                PaeoniaLoadingState {
                    ProgressView().tint(.paeoniaAccentPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .zIndex(1)
            } else if let invite = viewModel.invite {
                readyContent(invite)
                    .transition(.opacity)
            } else {
                PaeoniaScreenScroll { errorContent }
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: contentPhase)
    }

    /// Which of the three surfaces (loading, invite, error) is showing, so the
    /// crossfade keys on the surface swap itself rather than on payload details.
    private var contentPhase: Int {
        if !viewModel.isPresentationReady {
            0
        } else if viewModel.invite != nil {
            1
        } else {
            2
        }
    }

    private func readyContent(_ invite: PairingInvite) -> some View {
        // Keep the invitation and scan controls in one reading order. A pinned
        // Share button can otherwise take focus before the QR and skip Scan.
        let actionsScroll = usesVoiceOver || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
        return PaeoniaScreenScroll {
            VStack(spacing: 0) {
                ZStack {
                    // Keep the footer below the fold on the first layout, letting
                    // the invite grow taller than the viewport when needed.
                    if !actionsScroll {
                        Color.clear
                            .containerRelativeFrame(.vertical) { height, _ in
                                max(height - 2 * PaeoniaSpacing.space24, 0)
                            }
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                    inviteDetails(invite, showsLetter: !actionsScroll)
                }

                if actionsScroll {
                    actionCluster(invite)
                        .padding(.top, PaeoniaSpacing.space24)
                    // Nothing new comes between the code and Share here.
                    letterRow
                        .padding(.top, PaeoniaSpacing.space24)
                }

                PairingInviteAccountFooter(
                    showsManageSubscription: showsManageSubscription,
                    onSignOut: onSignOut,
                    onDeleteAccount: onDeleteAccount
                )
                .padding(.top, PaeoniaSpacing.space24)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !actionsScroll {
                actionCluster(invite)
                    .padding(.top, PaeoniaSpacing.space12)
                    .onboardingBottomBarFade()
                    .paeoniaBannerBottomEdge()
            }
        }
        .animation(PaeoniaMotion.stateChange, value: invite.id)
        .animation(PaeoniaMotion.homeLayoutChange, value: offersLetter)
    }

    private func actionCluster(_ invite: PairingInvite) -> some View {
        PairingInviteActionCluster(
            invite: invite,
            share: share,
            shareMessage: firstDay?.shareMessage ?? .pairingInviteShareMessage,
            isBusy: viewModel.isBusy,
            submission: joinCodeSubmission,
            onShare: { letterInvitation.isOffered = true },
            onRetry: prepareShare,
            onEnterCode: { isEnteringCode = true }
        )
    }

    private func inviteDetails(_ invite: PairingInvite, showsLetter: Bool) -> some View {
        VStack(spacing: PaeoniaSpacing.space20) {
            header

            // The waiting line belongs to the invitation, and its orb brings its own air.
            VStack(spacing: PaeoniaSpacing.space8) {
                PairingInviteCodeBlock(
                    invite: invite,
                    share: share,
                    ownerID: viewModel.userID,
                    shielded: shielded,
                    didCopyCode: viewModel.didCopyCode,
                    onCopy: copyInviteCode,
                    onNewCode: { isConfirmingNewCode = true }
                )
                .disabled(viewModel.isBusy)

                PairingInviteWaitingLine(notifiesOnJoin: firstDay?.notificationsAllowed == true)
            }

            if let firstDay {
                InviterQuestionsRow(model: firstDay)
            }

            if showsLetter {
                letterRow
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var letterRow: some View {
        if let waitingLetter, offersLetter {
            WaitingLetterRow(letter: waitingLetter, invitation: letterInvitation, zoom: letterZoom)
        }
    }

    private var header: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(.pairingInviteTitle)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(visibleURL == nil ? .pairingInviteMessage : .pairingInviteQrGuide)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }

    private var errorContent: some View {
        PaeoniaEmptyStateView(
            title: .pairingInviteErrorTitle,
            message: viewModel.error?.message(viewModel.errorFailure) ?? .commonActionFailedMessage,
            systemImage: "exclamationmark.icloud.fill"
        ) {
            Button {
                Task {
                    await viewModel.createInvite()
                }
            } label: {
                Label {
                    Text(.pairingInviteRetryButton)
                } icon: {
                    Image(systemName: "arrow.clockwise")
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.isLoading))
            .disabled(viewModel.isLoading)
        }
    }
}

// MARK: - Actions

private extension PairingInviteContent {
    /// Changing either the invite or the account keys invalidates every way of sharing.
    func prepareShare() {
        guard let invite = viewModel.invite, let ownerID = viewModel.userID else {
            prepared = nil
            return
        }
        do {
            #if DEBUG
            if sampleScan != nil {
                prepared = (shareKey, .ready(try PairingInvitationSample.outgoing(invite)))
                return
            }
            #endif
            prepared = (shareKey, .ready(try PrivatePairingInvites.shareURL(for: invite, ownerID: ownerID)))
            bannerCenter.dismiss(for: .pairingShare)
        } catch {
            prepared = (shareKey, .failed)
            bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)), for: .pairingShare)
        }
    }

    /// Seals this person's name and photo into the invite, so the partner who opens the
    /// link sees who they are joining. A failure leaves "Your partner" on their screen.
    func publishPreview(_ key: [String?]?) async {
        guard key != nil, let invite = viewModel.invite, let ownerID = viewModel.userID else { return }
        #if DEBUG
        if sampleScan != nil { return }
        #endif
        for delay in [5, 20, 60] {
            do {
                try await PrivatePairingInvites.publishPreview(
                    for: invite, ownerID: ownerID, name: ownName, photoAssetID: ownPhotoAssetID
                )
                return
            } catch {
                guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
            }
        }
    }

    func showBanner(for error: PairingInviteFlowError?) {
        guard let error, error != .createFailed else {
            return
        }

        let failure = viewModel.errorFailure
        bannerCenter.show(
            .error(message: String(localized: error.message(failure)), timing: .forFailure(failure)),
            for: .pairingInvite
        )
        viewModel.clearError()
    }

    func replaceInviteCode() {
        Task {
            if !(await viewModel.revokeAndCreateNewInvite()) {
                onRefreshAccess()
            }
        }
    }

    /// The partner may have joined or another device may have replaced the code.
    func refreshOnForeground() {
        onRefreshAccess()
        Task { await viewModel.refreshPresentedInvite() }
    }

    func copyInviteCode(_ code: String) {
        guard !shielded else { return }
        // The copy holds the private second group. Paste it soon; it won't linger for later apps.
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: code]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120),
            ]
        )
        PaeoniaHaptics.confirmed()
        AccessibilityNotification.Announcement(String(localized: .pairingInviteCopiedAnnouncement)).post()
        viewModel.noteCodeCopied()
        letterInvitation.isOffered = true
    }
}
