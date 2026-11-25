---
name: paeonia-ios
description: Paeonia iOS app architecture. Use before changing Swift or SwiftUI code in the app, widget or extensions, especially state, persistence, live data or partner names.
---

# Paeonia iOS

Never silently drop a user's content. Only an explicit user action (deleting, leaving the relationship, signing out) removes local data.

Read the guide for the kind of change. Paths are relative to the repository root.

| Change | Read |
|---|---|
| Architecture, state, persistence, concurrency, launch readiness | `docs/agent-guides/ios-architecture.md` |
| Visual, interaction, motion, accessibility or widget | `docs/agent-guides/ios-design.md` |
| A new screen or feature, or a developer scenario | `docs/developer-scenario-harness.md` |
| Text a person reads | the `paeonia-copy` skill |
| Auth, RPC or backend client | the `paeonia-backend` skill. Writes and one-shot reads go over HTTP through `PaeoniaShared/PaeoniaConvexClient.swift`. |

The Xcode project uses filesystem-synchronized groups, so a new `.swift` file under a synchronized folder is included without editing `project.pbxproj`.

## Partner names

A person can give their partner a nickname, and the server keeps it private to them. Every screen, widget and VoiceOver label shows the nickname where it would show the partner's name.

- `PartnerName` (`PaeoniaApp/Services/Access/PartnerName.swift`) is the one place that decides the name. `AccessRouteResolution.partnerName` builds it from the access snapshot. Views and view models take the resolved name and pass it down. A new feature that needs the partner's name takes it from there, never from a new server field.
- A widget gets the name from App Group data written from the resolved name (`WidgetSyncIdentityStore`), or from a server field that already applied the nickname. Push titles and `sender_name` come from the server.
- A new backend field that carries a partner's name must go through `nameForViewer` (`backend/convex/lib/partnerNames.ts`; `partnerNames.test.ts` fails a field that skips it), because the server cannot apply a nickname to a name it did not resolve.

## Live data

- Convex subscriptions hydrate the local store and never feed views directly. View models read local data first and re-read it when `LocalStoreChanges.changes(in:)` reports a write. Repositories call `LocalStoreChanges.post` after each committed write, so add the call to any new shared repository.
- Writes go through the pending-operation outbox and `PaeoniaConvexClient`.
- `LiveQueryService.subscribe` decodes with `PaeoniaConvexClient.decoder`. Pass `Double` for `v.number()` arguments, and omit optional keys instead of passing `nil`.
- A new live feed is a `LiveFeed` registered in `LiveFeedRegistry.makeFeeds`. It must stop writing once its task is cancelled.
- Every open app holds its subscriptions, and each costs server CPU whenever it re-runs, so choose a feed's `activation` deliberately. `.always` is for data that matters on every screen or that a background job reads, such as a tab badge, Home, a notification or a background upload, unless another feed or a touch covers it. Otherwise use `.whileNeeded(topics)` and publish the topics from the screen through `LiveFeedDemand`.
- Never call `logout()` on the live Convex client. It signs out of Clerk. Sign out through Clerk and the client follows.
- The widget and notification extensions stay HTTP-only. Do not link ConvexMobile into them.
- Keep the x86_64 exclusion for simulator builds. ConvexMobile's static library has no x86_64 simulator slice.
