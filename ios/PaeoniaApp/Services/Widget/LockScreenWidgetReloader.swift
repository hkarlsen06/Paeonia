import Foundation
import UIKit
// WidgetCenter is not marked Sendable, but reloading from the main actor is safe.
@preconcurrency import WidgetKit

/// Asks WidgetKit to rebuild the widgets that read the shared snapshot: the Lock
/// Screen ones, the Home Screen ones except the drawing, and the call controls.
/// The app updates the private projection before WidgetKit reads it alongside progress.
/// These widgets are hidden while Paeonia is open, so the app reloads them
/// once as it leaves the foreground instead of after every change.
nonisolated enum LockScreenWidgetReloader {
    static func reload() {
        // Marks the cache old, so the reload fetches even right after another one.
        UserDefaults(suiteName: PaeoniaAppGroup.identifier)?
            .set(Date(), forKey: LockScreenCache.invalidatedAtKey)
        Task { @MainActor in
            await WidgetDetailsPublisher.shared.refresh()
            WidgetTimelineReloads.reload(SnapshotWidgetKind.all)
        }
        reloadControls()
    }

    /// Rebuilds call controls after pairing changes or a privacy purge.
    static func reloadControls() {
        Task { @MainActor in
            ControlCenter.shared.reloadAllControls()
        }
    }

    /// For a write the server accepted or refused for good. While the app is open the reload
    /// as it leaves covers it, so this only reloads when the app is not in front.
    static func reloadIfNotActive(after kind: SyncPendingOperationKind?) {
        guard kind?.changesLockScreenWidgets == true else { return }
        Task { @MainActor in
            guard UIApplication.shared.applicationState != .active else { return }
            reload()
        }
    }
}

nonisolated extension SyncPendingOperationKind {
    /// Whether a successful write of this kind changes what a snapshot widget
    /// shows: the start date, countdowns, visits and birthdays, the daily answer (and so the streak),
    /// location sharing, and any move in a game.
    var changesLockScreenWidgets: Bool {
        switch self {
        case .setRelationshipStartedOn,
             .saveCountdown, .deleteCountdown, .setBirthday,
             .saveVisit, .deleteVisit,
             .submitDailyAnswer,
             .updateLocationSharingPreference,
             .pickDrawWord, .submitGameDrawing, .reopenGameDrawing, .submitGameGuess, .giveUpGameRound,
             .storyChainStartStory, .storyChainAddLine,
             .lockMindMeldWord, .countMindMeldRound,
             .piccanteChoose, .piccanteHide, .piccanteBite, .piccanteRematch,
             .placeConsensioSpot, .guessConsensioSpot,
             .guessMySpotSend, .guessMySpotGuess,
             .exquisiteCorpseSubmitPart,
             .boardGameMove, .boardGameRematch:
            true
        default:
            false
        }
    }
}
