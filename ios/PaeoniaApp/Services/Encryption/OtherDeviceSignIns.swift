import ClerkKit
import Foundation

/// Removal is the one account operation that also signs out the user's
/// other devices. Keep SDK sessions on the main actor and out of Convex.
@MainActor
struct OtherDeviceSignIns {
    struct Incomplete: Error {}

    struct SignIn {
        let id: String
        let end: @MainActor () async throws -> Void
    }

    let stillCurrent: @MainActor () -> Bool
    let listOthers: @MainActor () async throws -> [SignIn]
    let keeping: String

    static func current() -> Self {
        let account = PaeoniaClerk.currentAccountID()
        let active = account.flatMap { _ in Clerk.shared.session?.id }
        return Self(
            stillCurrent: {
                account != nil && active != nil && account == PaeoniaClerk.currentAccountID()
                    && Clerk.shared.session?.id == active
            },
            listOthers: {
                guard let user = Clerk.shared.user, user.id == account else { throw Incomplete() }
                return try await user.getSessions().compactMap { session in
                    guard session.status == .active || session.status == .pending else { return nil }
                    return SignIn(id: session.id) { _ = try await session.revoke() }
                }
            },
            keeping: active ?? ""
        )
    }

    func endOthers() async throws {
        do {
            guard stillCurrent(), !keeping.isEmpty else { throw Incomplete() }
            for signIn in try await listOthers() where signIn.id != keeping {
                try Task.checkCancellation()
                guard stillCurrent() else { throw Incomplete() }
                try await signIn.end()
            }
            guard stillCurrent(), try await listOthers().allSatisfy({ $0.id == keeping }),
                  stillCurrent() else { throw Incomplete() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Incomplete()
        }
    }
}
