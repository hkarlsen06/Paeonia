import SwiftUI

/// The screen for someone who has a partner's code. The root shows it instead of
/// the paywall or the invite screen while a code is saved. It shows who the code
/// belongs to and joins them. A code the server turns down stays saved as refused,
/// and the screen asks for a new one. Without a code the person goes back to the
/// screen this one stood in for.
struct PairingJoinView: View {
    let viewModel: PairingJoinViewModel
    /// The saved partner code. Nil only for a moment while the screen leaves.
    let invite: PendingJoinInvite?
    /// This person. A former partner's screen shows their photo next to the partner's.
    let session: AuthSession?
    /// The joiner has no subscription of their own, so this screen stands in for
    /// the paywall. It says the partner's subscription covers them and keeps the
    /// paywall's sign out and delete account actions in its More options menu.
    let replacesPaywall: Bool
    /// Checks a code typed in the code sheet and, if it works, saves it as the
    /// partner code.
    let joinCodeSubmission: PairingCodeSubmission
    let onAccepted: () -> Void
    /// Saves the code as refused.
    let onRefused: (PendingJoinInvite) -> Void
    /// Forgets the saved code.
    let onForgetCode: () -> Void
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void
    var hasInterruptedSetup = false
    var hasWaitingDrawing: () -> Bool = { false }

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(PairingHeartTravel.self) private var travel: PairingHeartTravel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The preview on screen. It only ever moves to a newer preview, so the content
    /// stays put while the app moves on after a join.
    @State private var shownPreview: PairingInvitePreview?
    @State private var isEnteringCode = false
    @State private var isConfirmingDelete = false
    @State private var isConfirmingSignOut = false
    @State private var isConfirmingStartFresh = false
    @State private var drawingConsent: PairingJoinViewModel.DrawingConsent?
    /// Keep the confirmed choice while the root resolves the new couple.
    @State private var didJoin = false
    /// Which of the two restore buttons shows the spinner.
    @State private var restoreChosen = false
    /// `isWaitingForPartner` as shown, changed inside an animation.
    @State private var showsWaiting = false

    var body: some View {
        OnboardingPage {
            ZStack {
                // Waiting for the inviter is a new step, so the screen fades to it whole
                // instead of reflowing text in place.
                content
                    .id(showsWaiting)
                    .transition(.opacity)
                    .accessibilityHidden(true, isEnabled: shownPreview == nil)

                if shownPreview == nil {
                    loadingOrFailure
                        .transition(.opacity)
                }
            }
        } actions: {
            actions
                .id(showsWaiting)
                .transition(.opacity)
                .screenEntrance(order: 4)
        }
        // A fade only, so Reduce Motion needs no branch.
        .animation(PaeoniaMotion.meaningfulMoment, value: shownPreview == nil)
        .animation(PaeoniaMotion.stateChange, value: viewModel.checkFailure)
        // In one animated transaction, so the bottom bar's height changes with the fade.
        .onChange(of: viewModel.isWaitingForPartner, initial: true) { _, waiting in
            withAnimation(PaeoniaMotion.stateChange) {
                showsWaiting = waiting
            }
        }
        .task(id: invite) {
            drawingConsent = nil
            isConfirmingStartFresh = false
            // A different code, from a new link, must not keep showing who the
            // last one belonged to.
            if code != nil, viewModel.preview(for: code) == nil {
                shownPreview = nil
            }
            await checkCode()
        }
        .onChange(of: viewModel.preview(for: code), initial: true) { _, preview in
            if let preview {
                shownPreview = preview
            }
        }
        .sheet(isPresented: $isEnteringCode) {
            PairingCodeEntrySheet(
                title: .pairingCodeEntryTitle,
                submitTitle: .pairingCodeEntrySubmit,
                submission: joinCodeSubmission
            )
        }
        .deleteAccountConfirmation(isPresented: $isConfirmingDelete, onDeleteAccount: onDeleteAccount)
        .signOutConfirmation(isPresented: $isConfirmingSignOut, onSignOut: onSignOut)
        .alert(Text(drawingTitle), isPresented: drawingAlert, presenting: drawingConsent) { consent in
            Button {
                guard consent == drawingApproval(restore: consent.restore) else { return }
                accept(restore: consent.restore)
            } label: { Text(.pairingJoinDrawingConfirm) }
            .accessibilityIdentifier("pairing.join.confirmDrawing")
            Button(role: .cancel) {} label: { Text(.commonCancel) }
        } message: { _ in
            Text(.pairingJoinDrawingNote)
        }
        .alert(Text(.pairingRestoreStartFreshConfirmTitle), isPresented: $isConfirmingStartFresh) {
            Button(role: .destructive) {
                join(restore: false)
            } label: {
                Text(.pairingRestoreStartFresh)
            }
            .accessibilityIdentifier("pairing.restore.startFresh.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: {
            Text(.pairingRestoreStartFreshConfirmMessage)
        }
    }

    // MARK: - Layout

    private var code: String? {
        invite?.code
    }

    /// A former partner whose shared things can still come back gets the restore
    /// offer, and everyone else the plain join.
    @ViewBuilder
    private var content: some View {
        if let shownPreview, isRestoreOffer {
            PairingJoinRestoreContent(
                preview: shownPreview,
                session: session,
                isWaitingForPartner: showsWaiting
            )
        } else {
            PairingJoinInviterContent(preview: shownPreview, session: session, isJoining: isJoining)
        }
    }

    private var isRestoreOffer: Bool {
        shownPreview?.canRestore == true || showsWaiting
    }

    /// A quiet spinner while the code is checked, why a refused code cannot work, or a
    /// retry when the check could not finish. The bottom buttons stay, so the person
    /// can always use another code or go back.
    @ViewBuilder
    private var loadingOrFailure: some View {
        if let refusal = invite?.refusal {
            PaeoniaEmptyStateView(title: .pairingJoinRefusedTitle, message: refusal.message, systemImage: "number")
        } else if let failure = viewModel.checkFailure, !viewModel.isChecking {
            PaeoniaLoadFailureView(
                failure: failure,
                offlineMessage: .pairingJoinErrorCheckFailed,
                failedMessage: .pairingJoinErrorCheckFailedLater
            ) {
                Button {
                    Task { await checkCode() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
            }
        } else {
            PaeoniaLoadingState {
                ProgressView().tint(.paeoniaAccentPrimary)
            }
        }
    }

    /// The main choice, with the coverage note above it, and the other ways out under
    /// it in the More options menu. The plain join keeps another code as a link,
    /// because that link also asks the person to join only their real partner.
    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            joinNotes

            if invite?.refusal != nil {
                otherCodeButton
            } else if isRestoreOffer {
                restoreButtons
            } else {
                joinButton(joinTitle, restore: false, id: "pairing.join.accept")
                    .buttonStyle(PaeoniaPrimaryButtonStyle(isComplete: isJoining))
                    .accessibilityValue(Text(.encryptionInviteWaitTitle), isEnabled: isJoining)
                    .disabled(!canJoin)

                Button {
                    isEnteringCode = true
                } label: {
                    Text(.pairingJoinNotYourPartner)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
            }

            if hasInterruptedSetup, !showsWaiting {
                Button(action: onForgetCode) { Text(.welcomeResumeReturn) }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                    .accessibilityIdentifier("pairing.join.resumeSetup")
            }

            moreOptionsMenu
        }
        .disabled(isJoining)
    }

    private var joinNotes: some View {
        Group {
            if replacesPaywall, !showsWaiting, invite?.refusal == nil {
                Text(.pairingJoinCovered)
            }
            // Clearing the checked code must not shrink the footer while the
            // invitation and its photos are still fading out.
            if !showsWaiting, let preview = shownPreview {
                Text(
                    preview.inviterDisplayName?.trimmedNonEmpty.map { .pairingJoinSavedWork($0) }
                        ?? .pairingJoinSavedWorkFallback
                )
                .accessibilityIdentifier("pairing.join.savedWork")
                if hasInterruptedSetup {
                    Text(.welcomeResumeJoinWarning)
                }
            }
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, PaeoniaSpacing.space8)
    }

    /// The way on when the saved code does not work.
    private var otherCodeButton: some View {
        Button {
            isEnteringCode = true
        } label: {
            Text(.pairingJoinOtherCode)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .accessibilityIdentifier("pairing.join.otherCode")
    }

    private var joinTitle: LocalizedStringResource {
        shownPreview?.inviterDisplayName?.trimmedNonEmpty.map { .pairingJoinTitle($0) } ?? .pairingJoinTitleFallback
    }

    private func joinButton(_ title: LocalizedStringResource, restore: Bool, id: String) -> some View {
        Button {
            join(restore: restore)
        } label: {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier(id)
    }

    private var canJoin: Bool {
        viewModel.preview(for: code) != nil && !viewModel.isChecking
    }

    private var isJoining: Bool {
        viewModel.isAccepting || didJoin
    }
}

// MARK: - Checking and accepting an invite

extension PairingJoinView {
    /// A refused code is never checked again. A code the server turns down is saved
    /// as refused, and the screen says why.
    private func checkCode() async {
        guard let invite, invite.refusal == nil,
              !(await viewModel.checkCode(
                  invite.code, currentUserID: session?.id, hasCredential: invite.reference != nil, replacingCheck: true
              )),
              !Task.isCancelled,
              case let .refused(refusal) = viewModel.lastError
        else {
            return
        }

        onRefused(invite.refused(refusal))
    }

    private var drawingAlert: Binding<Bool> {
        Binding(get: { drawingConsent != nil }, set: { if !$0 { drawingConsent = nil } })
    }

    private var drawingTitle: LocalizedStringResource {
        drawingConsent?.partnerName.map { .pairingJoinDrawingTitle($0) } ?? .pairingJoinDrawingFallback
    }

    private func join(restore: Bool) {
        if hasWaitingDrawing() {
            drawingConsent = drawingApproval(restore: restore)
        } else {
            accept(restore: restore)
        }
    }

    private func drawingApproval(restore: Bool) -> PairingJoinViewModel.DrawingConsent? {
        viewModel.drawingConsent(for: code, reference: invite?.reference, restore: restore)
    }

    /// With `restore`, asks the inviter to bring back what the two had. The screen then
    /// waits for their answer, and either answer pairs the two.
    private func accept(restore: Bool) {
        guard !viewModel.isBusy, !didJoin, let invite, let ownerID = session?.id, let shownPreview else {
            return
        }

        restoreChosen = restore
        let tripID = isRestoreOffer ? nil : travel?.lift(reduceMotion: reduceMotion)
        PaeoniaHaptics.partnerJoinSent()
        Task {
            let accepted = await viewModel.acceptCheckedInvite(
                invite, ownerID: ownerID, preview: shownPreview, restore: restore
            )
            if !accepted || viewModel.isWaitingForPartner { travel?.finish(tripID) }
            if accepted {
                bannerCenter.dismiss(for: .pairingCode)
                guard !viewModel.isWaitingForPartner else {
                    return
                }
                // The root forgets the code once the paired screen is in place.
                // Forgetting it here would show the previous screen for a moment.
                didJoin = true
                onAccepted()
            } else if case let .refused(refusal) = viewModel.lastError {
                self.shownPreview = nil
                onRefused(invite.refused(refusal))
            } else if let error = viewModel.lastError {
                bannerCenter.show(error.banner, for: .pairingCode)
            }
        }
    }
}

// MARK: - Restore and account actions

extension PairingJoinView {
    /// "Bring it back" first and "Start fresh" quieter under it, or only "Start
    /// fresh instead" while the inviter decides.
    @ViewBuilder
    private var restoreButtons: some View {
        let isFreshLoading = (viewModel.isAccepting && !restoreChosen) || didJoin
        if showsWaiting {
            startFreshButton(.pairingRestoreWaitingStartFresh, id: "pairing.join.restore.startFreshInstead")
                .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: isFreshLoading))
        } else {
            joinButton(.pairingRestoreBringBack, restore: true, id: "pairing.join.restore.bringBack")
                .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.isAccepting && restoreChosen))
                .disabled(!canJoin)
            startFreshButton(.pairingRestoreStartFresh, id: "pairing.join.restore.startFresh")
                .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isFreshLoading))
                .disabled(!canJoin)
        }
    }

    private func startFreshButton(_ title: LocalizedStringResource, id: String) -> some View {
        Button {
            isConfirmingStartFresh = true
        } label: {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier(id)
    }

    /// The other ways out: another code (the plain join has it as a link instead),
    /// inviting instead, and the paywall's account actions when this screen stands
    /// in for it. While the inviter decides, only the account actions.
    @ViewBuilder
    private var moreOptionsMenu: some View {
        if (!showsWaiting && (!hasInterruptedSetup || isRestoreOffer)) || replacesPaywall {
            Menu {
                if isRestoreOffer, !showsWaiting {
                    Button {
                        isEnteringCode = true
                    } label: {
                        Label { Text(.pairingJoinOtherCode) } icon: { Image(systemName: "number") }
                    }
                }

                if !showsWaiting, !hasInterruptedSetup {
                    Button(action: onForgetCode) {
                        Label { Text(.pairingJoinNoCode) } icon: { Image(systemName: "person.badge.plus") }
                    }
                }

                if replacesPaywall {
                    Section {
                        Button {
                            isConfirmingSignOut = true
                        } label: {
                            Label { Text(.authSignOutButton) } icon: {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                            }
                        }

                        Button(role: .destructive) {
                            isConfirmingDelete = true
                        } label: {
                            Label { Text(.authDeleteAccountButton) } icon: { Image(systemName: "trash") }
                        }
                    }
                }
            } label: {
                Text(.pairingRestoreMoreOptions)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityIdentifier("pairing.join.moreOptions")
        }
    }
}
