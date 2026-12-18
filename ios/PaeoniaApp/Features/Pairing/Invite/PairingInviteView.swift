import SwiftUI

/// The screen an entitled but unpaired user sees. It shows their invite code, lets
/// them enter a partner's code instead, and offers their first question to answer
/// while they wait.
///
/// The default view models are built once after the view appears. Building it in `init`
/// would repeat its setup (service creation, reading saved data) on every parent redraw.
struct PairingInviteView: View {
    @State private var viewModel: PairingInviteViewModel?
    @State private var firstDayModel: InviterFirstDayModel?

    private let userID: String?
    private let displayName: String?
    private let photoAssetID: UUID?
    private let showsManageSubscription: Bool
    private let joinCodeSubmission: PairingCodeSubmission
    private let onRefreshAccess: () -> Void
    private let onSignOut: () -> Void
    private let onDeleteAccount: () -> Void

    /// - Parameters:
    ///   - joinCodeSubmission: Checks a partner's code typed in the code sheet. If it
    ///     works the root saves it and shows the join screen.
    ///   - showsManageSubscription: The person pays through the App Store, so a
    ///     button in the footer opens Apple's subscription sheet.
    ///   - onRefreshAccess: Called when access should be checked again.
    ///   - onSignOut: Called after the person confirms signing out from the footer.
    ///   - onDeleteAccount: Called after the person confirms deleting the account.
    init(
        session: AuthSession?,
        viewModel: PairingInviteViewModel? = nil,
        firstDayModel: InviterFirstDayModel? = nil,
        showsManageSubscription: Bool,
        joinCodeSubmission: PairingCodeSubmission,
        onRefreshAccess: @escaping () -> Void,
        onSignOut: @escaping () -> Void,
        onDeleteAccount: @escaping () -> Void
    ) {
        userID = session?.id
        displayName = session?.displayName
        photoAssetID = session?.profilePhotoAssetID
        self.showsManageSubscription = showsManageSubscription
        _viewModel = State(initialValue: viewModel)
        _firstDayModel = State(initialValue: firstDayModel)
        self.joinCodeSubmission = joinCodeSubmission
        self.onRefreshAccess = onRefreshAccess
        self.onSignOut = onSignOut
        self.onDeleteAccount = onDeleteAccount
    }

    var body: some View {
        ZStack {
            if let viewModel {
                PairingInviteContent(
                    viewModel: viewModel,
                    firstDay: firstDayModel,
                    showsManageSubscription: showsManageSubscription,
                    joinCodeSubmission: joinCodeSubmission,
                    ownName: displayName,
                    ownPhotoAssetID: photoAssetID,
                    onRefreshAccess: onRefreshAccess,
                    onSignOut: onSignOut,
                    onDeleteAccount: onDeleteAccount
                )
            } else {
                ProgressView()
                    .tint(.paeoniaAccentPrimary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            if viewModel == nil {
                viewModel = PairingInviteViewModel(userID: userID)
            }
            if firstDayModel == nil {
                firstDayModel = InviterFirstDayModel(
                    ownerUserID: userID.flatMap(UUID.init(uuidString:)),
                    authorName: displayName
                )
            }
        }
    }
}

#Preview {
    PairingInviteView(
        session: AuthSession(
            id: UUID().uuidString,
            provider: .apple,
            displayName: "Alvilde",
            timeZoneID: "Europe/Oslo",
            profilePhotoAssetID: nil,
            profileStatus: .complete
        ),
        showsManageSubscription: true,
        joinCodeSubmission: PairingCodeSubmission(check: { _ in false }, accept: { _ in }),
        onRefreshAccess: {},
        onSignOut: {},
        onDeleteAccount: {}
    )
    .environment(PaeoniaBannerCenter())
    .padding()
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}
