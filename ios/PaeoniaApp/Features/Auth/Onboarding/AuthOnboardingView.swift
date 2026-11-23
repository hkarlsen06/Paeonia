import PhotosUI
import SwiftUI
import UIKit

/// Profile setup right after the first sign-in, in two pages.
///
/// The first page asks for a photo and a name, both required. A Google photo imported
/// at sign-in shows in the avatar and counts as the photo. Continue sits at the bottom,
/// with sign out and account deletion as quiet links under it. The keyboard covers them
/// while the name is typed, and the keyboard's Continue key submits.
///
/// The start date is asked before sign-in (`WelcomeStartDateStep`).
///
/// The second page asks whether to share usage statistics (`UsageSharingQuestionView`),
/// here rather than as a pop-up later. Answering saves the profile.
struct AuthOnboardingView: View {
    let isWorking: Bool
    /// The photo already on the account, such as the imported Google photo.
    let savedPhotoAssetID: UUID?
    let onCompleteOnboarding: (String, Data?) -> Void
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void
    /// The signed-in user id as the session spells it, which keys the usage answer.
    private let sessionUserID: String?

    @State private var displayName: String
    @State private var selectedProfilePhotoItem: PhotosPickerItem?
    @State private var selectedProfilePhotoData: Data?
    @State private var selectedProfilePhotoImage: Image?
    @State private var photoEncodeTask: Task<Data?, Never>?
    @State private var isLoadingPhoto = false
    @State private var profilePhotoCropDraft: ProfilePhotoCropDraft?
    @State private var isConfirmingDelete = false
    @State private var page = Page.profile
    /// The user tapped Continue. The spinner shows only while that save runs,
    /// not while a sign-out from the menu is running.
    @State private var hasSubmitted = false
    /// Continue was tapped without a photo. The photo nudges and a callout under it
    /// says why, until a photo is picked.
    @State private var photoNudge = AuthOnboardingPhotoNudge()
    @FocusState private var isNameFocused: Bool
    @AccessibilityFocusState private var isPhotoFocused: Bool
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// Missing in previews and tests, which then skip the usage page.
    @Environment(UsageSharingModel.self) private var usageSharing: UsageSharingModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Page {
        case profile
        case usage
    }

    private static let photoFieldID = "auth.onboarding.photoField"

    init(
        session: AuthSession?,
        isWorking: Bool,
        onCompleteOnboarding: @escaping (String, Data?) -> Void,
        onSignOut: @escaping () -> Void,
        onDeleteAccount: @escaping () -> Void
    ) {
        self.isWorking = isWorking
        self.savedPhotoAssetID = session?.profilePhotoAssetID
        self.onCompleteOnboarding = onCompleteOnboarding
        self.onSignOut = onSignOut
        self.onDeleteAccount = onDeleteAccount
        sessionUserID = session?.id
        _displayName = State(initialValue: session?.displayName ?? "")
    }

    var body: some View {
        ZStack {
            switch page {
            case .profile:
                profilePage
                    .transition(pageTransition(edge: .leading))
            case .usage:
                UsageSharingQuestionView(onAnswer: answerUsageQuestion)
                    .disabled(isSaving)
                    .transition(pageTransition(edge: .trailing))
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: page)
        .task(id: selectedProfilePhotoItem) {
            await loadProfilePhoto(from: selectedProfilePhotoItem)
        }
        .sheet(item: $profilePhotoCropDraft) { draft in
            PaeoniaProfileImageCropSheet(
                image: draft.image,
                onCrop: applyCroppedProfilePhoto,
                onCancel: { profilePhotoCropDraft = nil }
            )
            .ignoresSafeArea()
        }
        .alert(
            Text(.authDeleteAccountConfirmTitle),
            isPresented: $isConfirmingDelete
        ) {
            Button(role: .destructive, action: onDeleteAccount) {
                Text(.authDeleteAccountConfirmAction)
            }

            Button(role: .cancel, action: {}) {
                Text(.authDeleteAccountConfirmCancel)
            }
        } message: {
            Text(.authDeleteAccountConfirmMessage)
        }
    }

    /// Pages slide like a push: the usage page comes in from the trailing edge and goes
    /// back out there. Reduce Motion crossfades.
    private func pageTransition(edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    private var profilePage: some View {
        ScrollViewReader { proxy in
            PaeoniaScreenScroll {
                onboardingContent
            }
            .scrollDismissesKeyboard(.interactively)
            // The photo can be scrolled off at large text sizes. Bring it back so the
            // nudge and the callout are seen.
            .onChange(of: photoNudge) { _, _ in
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                    proxy.scrollTo(Self.photoFieldID, anchor: .top)
                }
            }
        }
        .paeoniaBottomBar(spacing: 0) {
            VStack(spacing: PaeoniaSpacing.space4) {
                completeButton
                accountActions
            }
            .padding(.top, PaeoniaSpacing.space12)
            .onboardingBottomBarFade()
            .screenEntrance(order: 4)
        }
    }

    private var onboardingContent: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            profilePhotoField
                .id(Self.photoFieldID)
                .screenEntrance(order: 1)

            Text(.authOnboardingTitle)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .screenEntrance(order: 2)

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                displayNameField

                if showsFirstNameHint {
                    Text(.authOnboardingDisplayNameFirstNameHint)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(PaeoniaMotion.stateChange, value: showsFirstNameHint)
            .screenEntrance(order: 3)
        }
        .frame(maxWidth: .infinity)
    }

    private var validatedName: String? {
        AuthDisplayNamePolicy.validatedName(from: displayName)
    }

    /// The two-word limit is otherwise invisible: a first name with a surname just
    /// leaves Continue disabled with no explanation.
    private var showsFirstNameHint: Bool {
        displayName.trimmedNonEmpty != nil && validatedName == nil
    }

    private var hasPhoto: Bool {
        selectedProfilePhotoData != nil || savedPhotoAssetID != nil
    }

    private var isSaving: Bool {
        hasSubmitted && isWorking
    }

    private var displayNameField: some View {
        TextField(
            text: $displayName,
            prompt: Text(.authOnboardingDisplayNamePlaceholder)
        ) {
            Text(.authOnboardingDisplayNameLabel)
        }
        .focused($isNameFocused)
        .textContentType(.givenName)
        .textInputAutocapitalization(.words)
        .autocorrectionDisabled()
        .submitLabel(.continue)
        .onSubmit(complete)
        .disabled(isWorking)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space12)
        .background(.paeoniaSurfaceSecondary)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
        .accessibilityIdentifier("auth.onboarding.displayName")
    }

    private var completeButton: some View {
        Button(action: complete) {
            Text(.authOnboardingCompleteButton)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSaving))
        // Stays tappable while something is missing, so a tap can point at it.
        .disabled(isWorking && !isSaving)
        .accessibilityIdentifier("auth.onboarding.complete")
    }

    /// Quiet links under Continue, like the paywall's footer.
    private var accountActions: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Button(action: onSignOut) {
                accountActionLabel(.authOnboardingSignOutButton)
            }

            Text(verbatim: "·")
                .accessibilityHidden(true)

            Button {
                isConfirmingDelete = true
            } label: {
                accountActionLabel(.authDeleteAccountButton)
            }
        }
        .buttonStyle(.plain)
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextTertiary)
        .disabled(isWorking)
    }

    private func accountActionLabel(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
    }

    private func complete() {
        guard !isWorking else {
            return
        }
        guard hasPhoto, validatedName != nil else {
            showMissingRequirements()
            return
        }

        isNameFocused = false
        finishProfilePage()
    }

    /// Points at what still blocks setup. A missing photo comes first: the keyboard
    /// goes away, the photo nudges, a callout says why, and VoiceOver moves to the
    /// photo. Only once there is a photo does a missing or too long name bring up the
    /// keyboard, which would otherwise cover the callout.
    private func showMissingRequirements() {
        PaeoniaHaptics.validationError()
        guard hasPhoto else {
            isNameFocused = false
            // The content moves on this animation. The callout follows a beat later.
            withAnimation(reduceMotion ? PaeoniaMotion.stateChange : PaeoniaMotion.cardReveal) {
                photoNudge.replay()
            }
            AccessibilityNotification.Announcement(
                String(localized: .authOnboardingProfilePhotoRequired)
            ).post()
            isPhotoFocused = true
            return
        }
        if validatedName == nil {
            isNameFocused = true
        }
    }
}

// MARK: - Saving

extension AuthOnboardingView {
    /// Goes on to the usage question, or saves the profile in a build that
    /// sends no usage statistics.
    private func finishProfilePage() {
        guard usageSharing != nil, sessionUserID != nil, PaeoniaAnalytics.isAvailable else {
            submit()
            return
        }
        PaeoniaHaptics.selection()
        page = .usage
    }

    /// Saves the answer on its way, and the profile, which moves the app on.
    private func answerUsageQuestion(_ shares: Bool) {
        if let usageSharing, let sessionUserID {
            Task {
                await usageSharing.answer(shares, for: sessionUserID)
            }
        }
        submit()
    }

    /// Saves the profile, which moves the app on to the next screen.
    private func submit() {
        guard !isWorking, let name = validatedName else {
            return
        }
        hasSubmitted = true
        PaeoniaHaptics.profileSetupSent()
        if let data = selectedProfilePhotoData {
            onCompleteOnboarding(name, data)
        } else if let photoEncodeTask {
            Task {
                let data = await photoEncodeTask.value
                onCompleteOnboarding(name, data)
            }
        } else {
            onCompleteOnboarding(name, nil)
        }
    }
}

// MARK: - Photo

extension AuthOnboardingView {
    private var profilePhotoField: some View {
        AuthOnboardingPhotoField(
            selection: $selectedProfilePhotoItem,
            image: selectedProfilePhotoImage,
            savedPhotoAssetID: savedPhotoAssetID,
            name: displayName,
            nudge: photoNudge,
            isLoading: isLoadingPhoto,
            isDisabled: isWorking,
            isFocused: $isPhotoFocused
        )
    }

    /// Loads the picked photo off the main actor and opens the crop sheet. A newer pick
    /// cancels an older load through `.task(id:)`. The selection is that id, so clearing
    /// it while this load still awaits cancels the load before the crop sheet opens. It is
    /// cleared after the last await, so the same photo can be picked again.
    private func loadProfilePhoto(from item: PhotosPickerItem?) async {
        guard let item else {
            return
        }

        isLoadingPhoto = true
        defer { isLoadingPhoto = false }

        let data = try? await item.loadTransferable(type: Data.self)
        guard !Task.isCancelled else {
            return
        }

        let image: UIImage? = if let data {
            await Task.detached(priority: .userInitiated) {
                ProfileEditorViewModel.cropReadyImage(from: data)
            }.value
        } else {
            nil
        }
        guard !Task.isCancelled else {
            return
        }

        selectedProfilePhotoItem = nil
        guard let image else {
            bannerCenter.show(
                .error(
                    title: String(localized: .authOnboardingPhotoLoadFailedTitle),
                    message: String(localized: .authOnboardingPhotoLoadFailedMessage)
                )
            )
            return
        }

        profilePhotoCropDraft = ProfilePhotoCropDraft(image: image)
    }

    private func applyCroppedProfilePhoto(_ image: UIImage) {
        profilePhotoCropDraft = nil
        selectedProfilePhotoData = nil
        photoEncodeTask?.cancel()
        withAnimation(PaeoniaMotion.stateChange) {
            selectedProfilePhotoImage = Image(uiImage: image)
        }
        PaeoniaHaptics.profilePhotoSet()
        let task = Task {
            let imageData = await ProfileEditorViewModel.encodeJPEG(image)
            guard !Task.isCancelled else { return nil as Data? }
            selectedProfilePhotoData = imageData
            return imageData
        }
        photoEncodeTask = task
    }
}

private struct ProfilePhotoCropDraft: Identifiable {
    let id = UUID()
    let image: UIImage
}

#if DEBUG
#Preview {
    NavigationStack {
        AuthOnboardingView(
            session: nil,
            isWorking: false,
            onCompleteOnboarding: { _, _ in },
            onSignOut: {},
            onDeleteAccount: {}
        )
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .background(.paeoniaBackgroundPrimary)
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
#endif
