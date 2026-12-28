import Foundation
import UIKit

/// Dynamic Home Screen quick actions on Paeonia's app icon ("Call <partner>" and "Video call").
/// Shown only while the person is paired with access and App Lock is off, and cleared on sign-out,
/// unpairing, access loss, privacy purge and while App Lock is on.
enum CallQuickActions {
    nonisolated static let voiceType = "no.paeonia.app.quickAction.call"
    nonisolated static let videoType = "no.paeonia.app.quickAction.videoCall"
    /// The couple a quick action was made for. iOS keeps showing the actions while the app is closed, and
    /// the person can get another partner on another device meanwhile.
    nonisolated static let coupleKey = "couple_id"

    /// What Home Screen quick actions should be on Paeonia's app icon right now.
    nonisolated enum Plan: Equatable, Sendable {
        /// Keep the current items while the launch state is still loading.
        case unchanged
        case clear
        case show(partnerName: String, coupleID: UUID)
    }

    nonisolated static func plan(
        state: AppState,
        partnerName: String?,
        coupleID: UUID?,
        isAppLockEnabled: Bool,
        isPurging: Bool
    ) -> Plan {
        if isAppLockEnabled || isPurging {
            return .clear
        }
        switch state {
        case .launching:
            return .unchanged
        case .paired:
            guard let name = partnerName?.trimmedNonEmpty, let coupleID else { return .clear }
            return .show(partnerName: name, coupleID: coupleID)
        default:
            return .clear
        }
    }

    static func items(partnerName: String, coupleID: UUID) -> [UIApplicationShortcutItem] {
        let userInfo = [coupleKey: coupleID.uuidString as NSString]
        return [
            UIApplicationShortcutItem(
                type: voiceType,
                localizedTitle: String(localized: .callsQuickActionCall(partnerName)),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "phone.fill"),
                userInfo: userInfo
            ),
            UIApplicationShortcutItem(
                type: videoType,
                localizedTitle: String(localized: .callsQuickActionVideoCall(partnerName)),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "video.fill"),
                userInfo: userInfo
            ),
        ]
    }

    static func sync(
        state: AppState,
        partnerName: String?,
        coupleID: UUID?,
        isAppLockEnabled: Bool,
        isPurging: Bool
    ) {
        switch plan(
            state: state,
            partnerName: partnerName,
            coupleID: coupleID,
            isAppLockEnabled: isAppLockEnabled,
            isPurging: isPurging
        ) {
        case .unchanged:
            break
        case .clear:
            clear()
        case let .show(partnerName, coupleID):
            UIApplication.shared.shortcutItems = items(partnerName: partnerName, coupleID: coupleID)
        }
    }

    static func clear() {
        guard UIApplication.shared.shortcutItems?.isEmpty == false else { return }
        UIApplication.shared.shortcutItems = []
    }

    /// Nil for an action that says no couple, when this phone can't tell either. The app then only opens.
    /// An action from an earlier build says none, and `heldCoupleID` is the couple that was on screen
    /// when it was made. 1.0.2 and earlier kept no such note.
    nonisolated static func request(
        for shortcutItem: UIApplicationShortcutItem, heldCoupleID: UUID?
    ) -> CallStartRequest? {
        guard shortcutItem.type == voiceType || shortcutItem.type == videoType else { return nil }
        let coupleID = (shortcutItem.userInfo?[coupleKey] as? String).flatMap(UUID.init(uuidString:)) ?? heldCoupleID
        guard let coupleID else { return nil }
        return CallStartRequest(
            video: shortcutItem.type == videoType, source: .quickAction, callee: .couple(coupleID))
    }

    /// Runs before the launch asks the server who the partner is, so the phone's note is still from the
    /// time the action was made.
    @discardableResult
    static func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        let heldCoupleID = UserDefaultsRootDeviceOwnerStore().heldCoupleID
        guard let request = request(for: shortcutItem, heldCoupleID: heldCoupleID) else { return false }
        CallStartRequests.shared.leave(request)
        return true
    }
}
