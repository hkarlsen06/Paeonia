---
name: sync-scheduler-model
description: Model check of the iOS sync scheduler (PaeoniaSyncService run lock, follow-ups, retry timer, reconnect runs, privacy purge). Use before changing PaeoniaSyncService, its Scheduling extension, NetworkPathSnapshot or waitsForItsRetry, and when a sync run races a purge or a write stays "sending".
---

# Sync scheduler model

`scripts/models/sync-scheduler.mjs` is a small model of `PaeoniaSyncService` that a search walks through every order of events in, within bounds. It checks two promises:

- **purgeExclusive.** No pending write is sent while a privacy purge deletes the couple's rows. Broken, a run writes old-couple data back mid-purge.
- **noStrandedWrite.** Once nothing runs and the phone reaches the server, no write still waits. Broken, a message sent offline stays "sending" after the connection returns.

Run it from the repository root. It needs only Node and takes about 40 seconds:

```sh
node scripts/models/sync-scheduler.mjs              # every variant
node scripts/models/sync-scheduler.mjs current      # one variant, with its counterexamples
```

CI runs it in `.github/workflows/smoke.yml`. Each line reads `ok` when the variant behaves as expected: `current` keeps both promises, and each other variant, the current code with one fix taken out, breaks the promise its bug broke. A `before-<sha>` variant puts back a past commit's bug, and `runOnce-ignores-schedule-generation` the race a review of this model found. A variant that stops breaking its promise means the model lost the power to see that bug.

## Covered code

| Swift | Model |
|---|---|
| `SyncRunLock` (`free`, `run`, `handover`, `privacyPurge`), `releaseRunLock`, `finishPrivacyPurgeQuiescence` | `lock` (`free`, `run`, `handover`, `purge`), `releaseRunLock`, the `purge:` steps |
| `scheduleSync`, `requestFollowUp`, `drainSyncRuns`, `finishScheduledSync`, `runOnce` | `scheduleSync`, `requestFollowUp`, the `drain(...)` steps, `ownsRun`, `finishDrain`, `run once` |
| `scheduledTask`, `activePipelineTasks` and what stop, configure and the purge cancel and await | `cancelSyncWork` |
| `scheduleRetryIfNeeded`, `runPendingOperationRetry` | `scheduleRetryIfNeeded`, `retry timer fires` |
| `configure(session:)`, `finishSessionTransition`, `start`, `stop` | `configure`, `handover: finish`, `start`, `stop` |
| `quiesceActiveWorkForPrivacyPurge`, `purgeRelationshipAccess` | `purge: stop sync work`, `purge: delete the couple's rows` |
| `NetworkPathSnapshot.mayHaveReconnected` | `mayHaveReconnected` |
| `PendingSyncOperationSnapshot.waitsForItsRetry` | `sendsNow` |

Last confirmed to describe the Swift at commit `06d9a6820`. Before you trust a pass, run `git log 06d9a6820..HEAD -- ios/PaeoniaApp/Services/Sync` and read each change against the table. Move the commit forward only after you have confirmed the model still matches.

## Changing the scheduler

1. Make the Swift change, then the same change in the model. One model step is the code between two `await`s on the actor. A return from an actor-isolated `async` function to a caller on the same actor does not suspend, so it stays in the caller's step.
2. Run the model. `current` must keep both promises.
3. When `current` breaks a promise, read the counterexample as a sequence of the Swift's events. Either the Swift has the bug, so fix the Swift, or the model takes a step the Swift can't, so fix the model and name the line of Swift that rules the step out.
4. When the change fixes a scheduler bug, add a `before-<sha>` variant that takes the fix out and the promise it breaks, so CI keeps showing the model can see it.

## Scope

The search runs two scenarios (`SCENARIOS`), each with the events that can break one promise, because all events together exhaust memory. The model leaves out server failures (every failed write failed offline), the foreground interval skip, `flushPendingWrites`'s timeout, live feeds and stream contents. `runOnce` runs only in the purge scenario.

It assumes Root configures a new sync session after every purge (`RootViewModel+AccessResolution`). A request that reaches `scheduleSync` while a purge holds the lock is dropped, and `finishPrivacyPurgeQuiescence` starts no run, so if Root kept the same session, a write saved during a purge would wait for the next trigger.
