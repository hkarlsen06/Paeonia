---
name: paeonia-ios
description: Paeonia iOS app architecture. Use before changing Swift or SwiftUI code in the app, widget or extensions, especially state, persistence, live data or partner names.
---

# Paeonia iOS

Read the guide for the kind of change. Paths are relative to the repository root.

| Change | Read |
|---|---|
| Architecture, state, persistence, concurrency, readiness | `docs/agent-guides/ios-architecture.md`. Loading keys exclude cosmetic identity updates; keep first presentation stable and offline content visible. |
| Visual or interaction | `docs/agent-guides/ios-design.md`. Keep the single plum theme, semantic tokens, Dynamic Type, Reduce Motion, contrast, VoiceOver, and the established wordmark, banner and confirmation surfaces. |
| Auth, RPC or backend client | the `paeonia-backend` skill. Writes and one-shot reads go over HTTP through `PaeoniaShared/PaeoniaConvexClient.swift`. |

The Xcode project uses filesystem-synchronized groups, so a new `.swift` file under a synchronized folder is included without editing `project.pbxproj`.

## Partner names

A person can give their partner a nickname, and the server keeps it private to them. Every screen, widget and VoiceOver label shows the nickname where it would show the partner's name.

- `PartnerName` (`PaeoniaApp/Services/Access/PartnerName.swift`) is the one place that decides the name. `AccessRouteResolution.partnerName` builds it from the access snapshot. Views and view models take the resolved name (`display`, `displayOrFallback`, or the `partnerDisplayName` strings that already hold it) and pass it down. A new feature that needs the partner's name takes it from the same place, never from a new server field.
- A widget gets the name from App Group data written from the resolved name (`WidgetSyncIdentityStore`) or from a server field that already applied the nickname. Push titles and `sender_name` come from the server.
- The server cannot show a nickname in a name it did not resolve, so a new backend field that carries a partner's name must go through `nameForViewer` (see `backend/docs/media-storage.md`).

## Live data

- Convex subscriptions hydrate the local store. They never feed views directly. View models re-read the store when `LocalStoreChanges.changes(in:)` reports a write, and they keep reading local data first. Repositories call `LocalStoreChanges.post` after each committed write, so add the call to any new shared repository.
- Writes go through the pending-operation outbox and `PaeoniaConvexClient`.
- `LiveQueryService.subscribe(_:args:as:)` decodes with `PaeoniaConvexClient.decoder`. Pass `Double` for `v.number()` arguments and omit optional keys instead of passing `nil`.
- A new live feed is a `LiveFeed` registered in `LiveFeedRegistry.makeFeeds`. A feed must stop writing once its task is cancelled.
- Every open app holds its subscriptions, and each costs server CPU whenever it re-runs, so a feed declares its `activation` deliberately. `.always` (the default) is for data that matters on every screen or that a background job reads, such as a tab badge, Home, a notification or a background upload, unless another feed or a touch covers it. Otherwise use `.whileNeeded(topics)`, and publish the topics from the screen through `LiveFeedDemand`. The coordinator stops an unneeded feed 30 seconds later.
- Never call `logout()` on the live Convex client. It signs out of Clerk. Sign out through Clerk and the client follows.
- The widget extension and notification extension stay HTTP-only. Do not link ConvexMobile into them.
- The ConvexMobile static library has no x86_64 simulator slice, so the project excludes x86_64 for simulator builds.
