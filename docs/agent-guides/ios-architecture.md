# iOS architecture

Organize by product feature, as `ios/PaeoniaApp/Features/` does. App-wide `Shared/` holds only components, extensions and design-system code that several features use. Inside a large feature, name subfolders for what they own, such as `AnswerFlow/`, `History/` or `Audio/`, next to `Models/`, `Data/` and `Components/`. Do not create `PrimaryFlow/`, `SecondaryFlow/`, `PureLogic/` or a feature-local `Shared/`.

Use SwiftUI for all UI. If UIKit looks necessary, stop and report why SwiftUI is not enough, which UIKit API you would use, and the tradeoff.

## One enum per lifecycle

When two or more stored properties together say what stage something is in, such as `isSending` with `sendFailed`, store one enum and derive the booleans from it. Separate flags can be set or cleared on their own, so a path that forgets one leaves a combination no screen expects. Reuse these before you add one:

- `GameSendState` is how a game's queued moves are doing. A game screen reads `isHeldOnPhone` or `isFailing`, never flags of its own.
- `SyncRunLock` is the sync service's one run slot. Only `finishPrivacyPurgeQuiescence` ends a privacy purge's hold.
- `MainTabView.isModalOpen` lists every sheet and cover on the tab view. Add a new one there, so moments that open by themselves wait for it.
- `ThreadChatDelivery` is where a chat message stands: sent, sending or failed.
- `ImageLoad<Key>` is a view's photo load. It keeps the key with the result, so a reused view never shows the last photo.
- `PendingSyncFailure` records why a queued write failed. Read `failedWhileOnline` or `lastFailureKind`, never the text in `lastError`.

## Stable first presentation

A screen that can be the first surface after launch keeps the launch surface up until its first layout is stable. Its view model exposes `isPresentationReady`. It turns true once every input that can change the first layout, offer, eligibility, entitlement, pairing or primary action has loaded or failed for good. The launch surface stays blank and has no copy, because it may show for a split second.

During a refresh, keep the last stable state on screen. Do not clear content, prices, trial, pairing, entitlement or invite state because a fetch started. Clearing an error banner does not make `isPresentationReady` false again.

## Presence

What this phone has in front is `PresenceFront`, and where the partner is, is `PartnerPlace`. The call's screen is a window above the app's, so a screen under it never disappears.

- Anything that tells the partner a screen is open, such as a heartbeat, a relay room or an open room, claims the screen's spot from `PresenceFront` and runs only while that spot is in front. `GameScreenLoops` and `WidgetLiveDrawing` already do. A new place joins `AppPlace` and `MainTabView.presencePlace`.
- A screen that says the partner is in a game, in the drawing or on Us asks `PartnerPlace`, never a room's or the server's flag alone.

## Swift concurrency gotchas

- Pass a stored `@MainActor () async -> T` property to another view through a closure literal, as in `Row(load: { await load() })`. Passing it directly warns "converting non-Sendable function value", and adding `@Sendable` to both types does not stop it.
- In `PaeoniaAppTests`, conform a test actor to a `nonisolated protocol` in an extension: `actor FakeCache { ... }`, then `extension FakeCache: ProfilePhotoImageCaching {}`. With the conformance on the actor itself, Xcode 27 can fail with "'nonisolated' on an actor's synchronous initializer is invalid". Whether it fails depends on how the build batches files, so a local build can pass while CI fails. The app target is not affected, because it defaults to `MainActor` isolation.

### `.task(id:)` keys hold only inputs that change what loads

`.task(id:)` cancels and restarts its task whenever the id changes. Key it on identity that changes what is fetched, usually a user or couple id. A cosmetic field in the id, such as a name or avatar that arrives after launch, cancels the running load. The symptom is a request that fails with `NSURLErrorCancelled` (-999) a beat after the screen appears and works on a manual retry. Route names, photos and labels through `.onChange` into a method that re-renders without fetching, as `DailyChallengeViewModel.refreshParticipants` does. Swallowing `URLError.cancelled` hides the banner but leaves the load cancelled, so fix the id.
