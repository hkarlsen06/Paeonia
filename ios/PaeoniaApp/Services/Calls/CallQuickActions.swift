import Foundation
import UIKit

/// Dynamic Home Screen quick actions on Paeonia's app icon ("Call <partner>" and "Video call").
/// Shown only while the person is paired with access and App Lock is off, and cleared on sign-out,
/// unpairing, access loss, privacy purge and while App Lock is on.
enum CallQuickActions {
    nonisolated static let voiceType = "no.paeonia.app.quickAction.call"
    nonisolated static let videoType = "no.paeonia.app.quickAction.videoCall"

    /// What Home Screen quick actions should be on Paeonia's app icon right now.
    nonisolated enum Plan: Equatable, Sendable {
        /// Keep the current items while the launch state is still loading.
        case unchanged
        case clear
        case show(partnerName: String)
    }

    nonisolated static func plan(
        state: AppState,
        partnerName: String?,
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
            guard let name = partnerName?.trimmedNonEmpty else { return .clear }
            return .show(partnerName: name)
        default:
            return .clear
        }
    }

    static func items(partnerName: String) -> [UIApplicationShortcutItem] {
        [
            UIApplicationShortcutItem(
                type: voiceType,
                localizedTitle: String(localized: .callsQuickActionCall(partnerName)),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "phone.fill")
            ),
            UIApplicationShortcutItem(
                type: videoType,
                localizedTitle: String(localized: .callsQuickActionVideoCall(partnerName)),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "video.fill")
            ),
        ]
    }

    static func sync(
        state: AppState,
        partnerName: String?,
        isAppLockEnabled: Bool,
        isPurging: Bool
    ) {
        switch plan(
            state: state,
            partnerName: partnerName,
            isAppLockEnabled: isAppLockEnabled,
            isPurging: isPurging
        ) {
        case .unchanged:
            break
        case .clear:
            clear()
        case let .show(partnerName):
            UIApplication.shared.shortcutItems = items(partnerName: partnerName)
        }
    }

    static func clear() {
        guard UIApplication.shared.shortcutItems?.isEmpty == false else { return }
        UIApplication.shared.shortcutItems = []
    }

    nonisolated static func request(for shortcutItem: UIApplicationShortcutItem) -> CallStartRequest? {
        switch shortcutItem.type {
        case voiceType:
            CallStartRequest(video: false, source: .quickAction)
        case videoType:
            CallStartRequest(video: true, source: .quickAction)
        default:
            nil
        }
    }

    @discardableResult
    static func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        guard let request = request(for: shortcutItem) else { return false }
        CallStartRequests.shared.leave(request)
        return true
    }
}
