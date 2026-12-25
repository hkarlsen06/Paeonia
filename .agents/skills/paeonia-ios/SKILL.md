---
name: paeonia-ios
description: Paeonia iOS app architecture. Use before changing Swift or SwiftUI code in the app, widget or extensions, especially state, persistence, live data or partner names, or when the developer names a screen the way users see it (Us, Chats, Games, You).
---

# Paeonia iOS

Never silently drop a user's content. Only an explicit user action (deleting, leaving the relationship, signing out) removes local data. Keep upgrades of the local store working, and extend `LocalStoreUpgradeTests` when you change the stored shape.

Read the guide for the kind of change. Paths are relative to the repository root.

| Change | Read |
|---|---|
| New features, modules, architecture, state, persistence, concurrency, launch readiness | `docs/ios/architecture.md` |
| Visual, interaction, motion, accessibility or widget | `docs/ios/design.md` |
| A new screen or feature, or a developer scenario | `docs/ios/developer-scenarios.md` |
| A screen the developer names as users see it (Us, Chats, Games, You) | `docs/ios/screens.md`, which maps it to code names |
| Text a person reads | the `paeonia-copy` skill |

## Partner names

`PartnerName` decides the name a person sees for their partner in the app, nickname included. Widgets, Live Activities and controls never get the partner's name: they say they, them and their (de, dem and deres in Bokmål, or "partneren din" where those can be read as something else). Pushes name nobody. For someone who turned it on, the phone puts the name in after the push arrives (`PartnerNameNotifications`).

## Live data

- Writes go through the pending-operation outbox and `PaeoniaConvexClient`.
- `LiveQueryService.subscribe` decodes with `PaeoniaConvexClient.decoder`. Pass `Double` for `v.number()` arguments, and omit optional keys instead of passing `nil`.
- Every open app holds its subscriptions, and each costs server CPU whenever it re-runs, so choose a feed's `activation` deliberately. `.always` is for data that matters on every screen or that a background job reads, such as a tab badge, Home, a notification or a background upload, unless another feed or a touch covers it. Otherwise use `.whileNeeded(topics)` and publish the topics from the screen through `LiveFeedDemand`.
- An app that opens or comes back sends every open subscription at once. Add a query the first screen can do without to `LiveOpening.waitingPaths`, and it starts a second later.
