# iOS architecture

Organize by product feature, as `ios/PaeoniaApp/Features/` does. App-wide `Shared/` holds only components, extensions and design-system code that several features use. Inside a large feature, name subfolders for what they own, such as `AnswerFlow/`, `History/` or `Audio/`, next to `Models/`, `Data/` and `Components/`. Do not create `PrimaryFlow/`, `SecondaryFlow/`, `PureLogic/` or a feature-local `Shared/`.

Write UI in SwiftUI. Wrap a UIKit view only for what SwiftUI lacks, as the PencilKit canvas, MapLibre and camera previews do, and name the missing SwiftUI API in your reply.

## Modules

Eight static libraries hold code that needs nothing from the app. The files stay in their feature folders, and `ios/Modules.xcconfig` lists which module compiles which file. A module uses only the ones named beside it, never the app.

| Module | Holds | Uses |
|---|---|---|
| `PaeoniaGameRules` | Game rules and the games' plain values | nothing |
| `PaeoniaDates` | Calendar days, server timestamps, milestones | nothing |
| `PaeoniaCrypto` | End-to-end encryption | `PaeoniaDates`, `PaeoniaGameRules` |
| `PaeoniaSearch` | What Search makes of the words, dates and names somebody types, and how well a text fits them | nothing |
| `PaeoniaBackend` | The Convex client and encrypted media transfer | `PaeoniaCrypto` |
| `PaeoniaDesign` | Colors, spacing, type, motion and plain building blocks | nothing |
| `PaeoniaScreens` | Building blocks that show app strings: buttons, load failures, notices, the partner's place in a toolbar | `PaeoniaDesign`, `PaeoniaBackend` |
| `PaeoniaAdmin` | The admin feature, screens included | `PaeoniaScreens` |

- A change inside a function in a module leaves every file outside it cached. A new or changed `package` declaration recompiles what uses the module, and a change in the app recompiles only the app.
- A new file in a folder that a list covers with `*` joins that module. In the other module folders the repo check fails until you add the file to a list. Anywhere else a new file is part of the app. Put a new rule engine in the `PaeoniaGameRules` list.
- Start a new feature modular: from its first commit, put the models, rules and services that need nothing from the app in a module. Use an existing module when the code fits its row above, and add one when it doesn't. Pass in app state as values and closures, so only the app-owned types listed below stay in the app target.
- Mark `package` only what code outside the module uses. A struct built outside needs a written `package init`.
- You need no `import` for a module, because `ios/PaeoniaShared/ModuleImports/` imports them for everyone. A test that reaches a module's internals adds `@testable import` with that module's name.
- SwiftData models and App Intents stay in the app, because their stored names and metadata belong to it. App images stay there too, because their symbols are generated for the app alone.
- A module with screens gets the app's string symbols, such as `.commonCancel`, from three things in its target: `$(PAEONIA_STRINGS_FILE)` in `INCLUDED_SOURCE_FILE_NAMES`, `STRING_CATALOG_GENERATE_SYMBOLS`, and an empty resources phase, without which Xcode skips the catalog. Strings are still written once, in the app's catalog, and ship in the app.
- A module reaches an app-owned object through a protocol in the environment. `noticeHost` shows a banner, and `partnerOverlayHost` places the partner's avatar.
- To add a module, copy an existing module target, give it its own file list in `ios/Modules.xcconfig`, add it to `PAEONIA_MODULE_FILES` and `PAEONIA_APP_MODULE_LINK` there, link it in the app, and export it in `App+Imports.swift`. It pays off when its files need nothing from the app and few declarations become `package`.
- The first five modules default to `nonisolated`, since their code runs off the main actor. The others default to `MainActor`, as the app does.

## One enum per lifecycle

When two or more stored properties together say what stage something is in, such as `isSending` with `sendFailed`, store one enum and derive the booleans from it. Separate flags can be set or cleared on their own, so a path that forgets one leaves a combination no screen expects. Reuse these before you add one: `GameSendState`, `SyncRunLock`, `MainTabView.isModalOpen`, `ThreadChatDelivery`, `ImageLoad<Key>` and `PendingSyncFailure`. Only `finishPrivacyPurgeQuiescence` ends a privacy purge's hold. Read a `PendingSyncFailure`'s `failedWhileOnline` or `lastFailureKind`, never the text in `lastError`.

## Stable first presentation

Keep the launch screen up until the first screen has a stable layout. Its view model exposes `isPresentationReady`. It turns true once every input that can change the first layout, offer, eligibility, entitlement, pairing or primary action has loaded or failed for good. The system and the app center the same mark. After a second `LaunchScreenCanvas` shows a spinner under it. The encryption check keeps the mark in place only on a phone with nothing saved to open, until the keys open or the person has a choice to make.

A paired phone never waits for that check. `EncryptionAccess.openSaved` opens the keys this phone saved after its last check, for reading only, and the check runs behind the app. Until it answers, `PaeoniaConvexClient` calls and `LiveQueryService` subscriptions wait in `waitUntilConfirmed()`, so screens load as they do on a slow connection. Call it yourself before `requireOnlineIdentity()` or a seal that runs outside a client call. If the check can't reach the server, the app stays readable, shows the offline notice and tries again. If the server says the device was removed, the keys lock and the saved approval is deleted.

On a cold launch, the tabs keep the mark over Home (`LaunchScreenHold`) for up to one second while the question, visits, calendar and location load. Today's question can open in place of Home. Creating a new day's question shares that same deadline. Otherwise Home opens with the portraits in place and the map animates behind them. Map tiles and later updates never hold up launch.

During a refresh, keep the last stable state on screen. Do not clear content, prices, trial, pairing, entitlement or invite state because a fetch started. Clearing an error banner does not make `isPresentationReady` false again.

## Swift concurrency gotchas

- Pass a stored `@MainActor () async -> T` property to another view through a closure literal, as in `Row(load: { await load() })`. Passing it directly warns "converting non-Sendable function value", and adding `@Sendable` to both types does not stop it.
- In tests, declare an actor's nonisolated-protocol conformance in an extension. On the actor itself, Xcode 27 fails some batch orders with "'nonisolated' on an actor's synchronous initializer is invalid", so a local build can pass while CI fails.

### `.task(id:)` keys hold only inputs that change what loads

`.task(id:)` cancels and restarts its task whenever the id changes. Key it on identity that changes what is fetched, usually a user or couple id. A cosmetic field in the id, such as a name or avatar that arrives after launch, cancels the running load. The symptom is a request that fails with `NSURLErrorCancelled` (-999) a beat after the screen appears and works on a manual retry. Route names, photos and labels through `.onChange` into a method that re-renders without fetching, as `DailyChallengeViewModel.refreshParticipants` does. Swallowing `URLError.cancelled` hides the banner but leaves the load cancelled, so fix the id.
