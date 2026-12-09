# iOS architecture

Organize by product feature, as `ios/PaeoniaApp/Features/` does. App-wide `Shared/` holds only components, extensions and design-system code that several features use. Inside a large feature, name subfolders for what they own, such as `AnswerFlow/`, `History/` or `Audio/`, next to `Models/`, `Data/` and `Components/`. Do not create `PrimaryFlow/`, `SecondaryFlow/`, `PureLogic/` or a feature-local `Shared/`.

Write UI in SwiftUI. Wrap a UIKit view only for what SwiftUI lacks, as the PencilKit canvas, MapLibre and camera previews do, and name the missing SwiftUI API in your reply.

## One enum per lifecycle

When two or more stored properties together say what stage something is in, such as `isSending` with `sendFailed`, store one enum and derive the booleans from it. Separate flags can be set or cleared on their own, so a path that forgets one leaves a combination no screen expects. Reuse these before you add one: `GameSendState`, `SyncRunLock`, `MainTabView.isModalOpen`, `ThreadChatDelivery`, `ImageLoad<Key>` and `PendingSyncFailure`. Only `finishPrivacyPurgeQuiescence` ends a privacy purge's hold. Read a `PendingSyncFailure`'s `failedWhileOnline` or `lastFailureKind`, never the text in `lastError`.

## Stable first presentation

A screen that can be the first surface after launch keeps the launch surface up until its first layout is stable. Its view model exposes `isPresentationReady`. It turns true once every input that can change the first layout, offer, eligibility, entitlement, pairing or primary action has loaded or failed for good. The launch surface has no copy, because it may show for a split second. After a second it shows a spinner under the mark (`LaunchScreenCanvas`). Home is held the same way: for up to a second, while today's question may still open in its place, the tabs keep a copy of the launch screen over Home (`LaunchScreenHold`), so on a quick phone and connection the launch screen goes straight to the question. Past that Home shows, and the question doesn't open by itself over it.

During a refresh, keep the last stable state on screen. Do not clear content, prices, trial, pairing, entitlement or invite state because a fetch started. Clearing an error banner does not make `isPresentationReady` false again.

## Presence

`PresenceFront` owns what this phone tells the partner it has in front, and `PartnerPlace` owns where the partner is. A new place joins `AppPlace` and `MainTabView.presencePlace`.

## Swift concurrency gotchas

- Pass a stored `@MainActor () async -> T` property to another view through a closure literal, as in `Row(load: { await load() })`. Passing it directly warns "converting non-Sendable function value", and adding `@Sendable` to both types does not stop it.
- In tests, declare an actor's nonisolated-protocol conformance in an extension. On the actor itself, Xcode 27 fails some batch orders with "'nonisolated' on an actor's synchronous initializer is invalid", so a local build can pass while CI fails.

### `.task(id:)` keys hold only inputs that change what loads

`.task(id:)` cancels and restarts its task whenever the id changes. Key it on identity that changes what is fetched, usually a user or couple id. A cosmetic field in the id, such as a name or avatar that arrives after launch, cancels the running load. The symptom is a request that fails with `NSURLErrorCancelled` (-999) a beat after the screen appears and works on a manual retry. Route names, photos and labels through `.onChange` into a method that re-renders without fetching, as `DailyChallengeViewModel.refreshParticipants` does. Swallowing `URLError.cancelled` hides the banner but leaves the load cancelled, so fix the id.
