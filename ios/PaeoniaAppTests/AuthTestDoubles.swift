import Foundation
@testable import PaeoniaApp

// swiftlint:disable async_without_await

actor AuthServiceSpy: AuthServicing {
    enum Operation: Hashable {
        case updateProfile
        case requestAccountDeletion
    }

    private var session: AuthSession?
    private let failingOperations: Set<Operation>
    private let accountDeletionOutcome: AccountDeletionOutcome
    /// Keeps `requestAccountDeletion` waiting until `releaseDelete()`.
    private let holdsDelete: Bool
    private var deleteStarted = false
    private var deleteStartedContinuation: CheckedContinuation<Void, Never>?
    private var deleteReleaseContinuation: CheckedContinuation<Void, Never>?

    init(
        session: AuthSession? = nil,
        failingOperations: Set<Operation> = [],
        accountDeletionOutcome: AccountDeletionOutcome = .completed,
        holdsDelete: Bool = false
    ) {
        self.session = session
        self.failingOperations = failingOperations
        self.accountDeletionOutcome = accountDeletionOutcome
        self.holdsDelete = holdsDelete
    }

    func waitForDeleteToStart() async {
        guard !deleteStarted else { return }
        await withCheckedContinuation { deleteStartedContinuation = $0 }
    }

    func releaseDelete() {
        deleteReleaseContinuation?.resume()
        deleteReleaseContinuation = nil
    }

    func restoreSession() async throws -> RestoredSession? {
        return session.map { RestoredSession(session: $0, access: nil) }
    }

    func signInWithApple(_ credential: AppleSignInCredential) async throws -> AuthSession {
        let session = AuthSession(
            id: "apple-test-user",
            provider: .apple,
            displayName: credential.givenName,
            timeZoneID: nil,
            profilePhotoAssetID: nil,
            profileStatus: .needsOnboarding
        )
        self.session = session
        return session
    }

    func signInWithGoogle() async throws -> AuthSession {
        let session = AuthSession(
            id: "google-test-user",
            provider: .google,
            displayName: nil,
            timeZoneID: nil,
            profilePhotoAssetID: nil,
            profileStatus: .needsOnboarding
        )
        self.session = session
        return session
    }

    func sendEmailCode(to emailAddress: String) async throws {}

    func signInWithEmailCode(_ code: String) async throws -> AuthSession {
        let session = AuthSession(
            id: "email-test-user",
            provider: .email,
            displayName: nil,
            timeZoneID: nil,
            profilePhotoAssetID: nil,
            profileStatus: .needsOnboarding
        )
        self.session = session
        return session
    }

    func completeOnboarding(
        displayName: String,
        timeZoneID: String,
        profilePhotoData: Data?
    ) async throws -> AuthSession {
        guard let session else {
            throw AuthServiceError.noActiveSession
        }

        let completedSession = session.completingOnboarding(
            displayName: displayName,
            timeZoneID: timeZoneID
        )
        self.session = completedSession
        return completedSession
    }

    func updateProfile(
        displayName: String,
        profilePhotoUpdate: AuthProfilePhotoUpdate
    ) async throws -> AuthSession {
        try failIfNeeded(.updateProfile)
        guard let session else {
            throw AuthServiceError.noActiveSession
        }

        let assetID: UUID? = switch profilePhotoUpdate {
        case .unchanged:
            session.customProfilePhotoAssetID
        case .replace:
            UUID(uuidString: "99999999-9999-9999-9999-999999999999")
        case .remove:
            nil
        }
        let updated = AuthSession(
            id: session.id,
            provider: session.provider,
            displayName: displayName,
            timeZoneID: session.timeZoneID,
            profilePhotoAssetID: nil,
            profileStatus: session.profileStatus,
            customProfilePhotoAssetID: assetID,
            providerProfilePhotoAssetID: session.providerProfilePhotoAssetID
        )
        self.session = updated
        return updated
    }

    func signOut() async throws {
        session = nil
    }

    func requestAccountDeletion(
        appleAuthorizationCode: String?
    ) async throws -> AccountDeletionOutcome {
        try failIfNeeded(.requestAccountDeletion)
        if holdsDelete {
            deleteStarted = true
            deleteStartedContinuation?.resume()
            deleteStartedContinuation = nil
            await withCheckedContinuation { deleteReleaseContinuation = $0 }
        }
        session = nil
        return accountDeletionOutcome
    }

    private func failIfNeeded(_ operation: Operation) throws {
        if failingOperations.contains(operation) {
            throw AuthServiceError.noActiveSession
        }
    }
}

extension AuthSession {
    nonisolated static func test(
        id: String = "11111111-1111-1111-1111-111111111111",
        profileStatus: AuthProfileStatus
    ) -> AuthSession {
        AuthSession(
            id: id,
            provider: .development,
            displayName: "Test account",
            timeZoneID: profileStatus == .complete ? "Europe/Oslo" : nil,
            profilePhotoAssetID: nil,
            profileStatus: profileStatus
        )
    }
}

// swiftlint:enable async_without_await
