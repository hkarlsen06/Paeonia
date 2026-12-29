---
name: sync-scheduler-model
description: Model check of the iOS sync scheduler (PaeoniaSyncService run lock, follow-ups, retry timer, reconnect runs, privacy purge). Use before changing PaeoniaSyncService, its Scheduling extension, NetworkPathSnapshot or waitsForItsRetry, and when a sync run races a purge or a write stays "sending".
---

# Sync scheduler model

`scripts/models/sync-scheduler.mjs` is a small model of `PaeoniaSyncService` that a search walks through every order of events in, within bounds. It checks three promises:

- **purgeExclusive.** No pending write is sent while a privacy purge deletes the couple's rows. Broken, a run writes old-couple data back mid-purge.
- **noStrandedWrite.** Once nothing runs and the phone reaches the server, no write still waits, except for a file that iOS is sending. Broken, a message sent offline stays "sending" after the connection returns.
- **inOrder.** A write never goes before an earlier one with files. Broken, the partner gets a text before the film it is about.

Run it from the repository root. It needs only Node and takes about 40 seconds:

```sh
node scripts/models/sync-scheduler.mjs              # every variant
node scripts/models/sync-scheduler.mjs current      # one variant, with its counterexamples
```

Each line reads `ok` when its variant behaves as its `expect` in `VARIANTS` says. A variant that stops breaking its promise means the model lost the power to see that bug.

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
| `UploadTransfers.isUnderway`, `ends()` and `watch`, `MediaUploader.handOver` | `write.file`, `a file arrives`, `read the end of an upload` |
| `mustWait` in the drain, `PendingSyncOperationSnapshot.goes(before:)`, `UploadTransfers.waiting` | `isBehind`, `write.held` |

Last confirmed to describe the Swift on 29 December 2026, with the uploads that iOS finishes while the app is closed. Before you trust a pass, run `git log --since=2026-12-30 -- ios/PaeoniaApp/Services/Sync ios/PaeoniaApp/Services/Media/UploadTransfers.swift` and read each change against the table. Move the date forward only after you have confirmed the model still matches.

## Changing the scheduler

1. Make the Swift change, then the same change in the model. One model step is the code between two `await`s on the actor. A return from an actor-isolated `async` function to a caller on the same actor does not suspend, so it stays in the caller's step.
2. Run the model. `current` must keep every promise.
3. When `current` breaks a promise, read the counterexample as a sequence of the Swift's events. Either the Swift has the bug, so fix the Swift, or the model takes a step the Swift can't, so fix the model and name the line of Swift that rules the step out.
4. When the change fixes a scheduler bug, add a `before-<sha>` variant that takes the fix out and the promise it breaks, so CI keeps showing the model can see it.

## Scope

The model leaves out server failures (every failed write failed offline), the limit on files that start early (`hasRoom`), the shorter retry delay of a write that others wait for (`hurry`), an app that iOS woke without a screen (`sendWhileClosed`), the foreground interval skip, `flushPendingWrites`'s timeout, live feeds and stream contents. `runOnce` runs only in the purge scenario.

The order part shows the rule as it was meant, so a pass says nothing about these:

- **The kind of failure.** In the model an earlier write with files always blocks. `goes(before:)` lets the next one pass after three tries that ended with a refusal, and after too many requests.
- **Interrupted writes.** A cancelled run changes nothing in the model. In the Swift it leaves the write as `.interrupted` or `.retrying`, which decides whether it blocks, whether it goes while its own files are on their way, and when the next run starts.
- **A plain text.** Every write in the order part has a file, so none stands for a text behind a film.
- **A new start of a file that stands still** (`UploadTransfers.startOver`).
- **A second queue**, such as a reply from a notification.

`BackgroundUploadTests` covers all five.

It assumes Root configures a new sync session after every purge (`RootViewModel+AccessResolution`). A request that reaches `scheduleSync` while a purge holds the lock is dropped, and `finishPrivacyPurgeQuiescence` starts no run, so if Root kept the same session, a write saved during a purge would wait for the next trigger.
