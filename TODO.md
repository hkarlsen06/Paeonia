# Follow-up work

## Convex runtime and capacity

The hosted backend runs the pinned `precompiled-2026-11-17-316a9b4` release with packaged jemalloc ([hosted deployment](backend/docs/hosted-deployment.md)). The runtime tools are in `/srv/convex-runtime/source` on `one-s`.

- [ ] Observe Paeonia on `one-s` for at least 48 hours of normal use, deploys and backup cycles. Record memory without file cache, RSS, swap, OOM events, CPU and request errors, and whether memory settles after bursts.
- [ ] Check APNs delivery through the Node action runtime on test devices: foreground, background and terminated app, badges and notification privacy settings.
- [ ] Profile and reduce the broad reads in `badges:get_badges` and the repeated badge preparation across push targets (`backend/convex/lib/badges.ts`, `backend/convex/pushQueue.ts`). Keep exact counts, access checks and notification privacy.
- [ ] Before launch, measure mixed traffic from several couples with realistic histories and devices, to set a capacity budget and find the next bottleneck.
- [ ] Trace the `usage_tracking` message `Failed to find component path despite thresholds being exceeded` to the operation that emits it, and check for an upstream fix.
- [ ] Move to a stable Convex release when one supersedes the pinned one. Rehearse it with the runtime procedure first, keep SQLite and R2 checkpoints consistent, and keep `STORAGE_MAX_INTERMEDIATE_PART_SIZE=5242880`.

## Found in the docs audit (2026-11-25)

- [ ] The `relationship_restore` push says "Open Paeonia to say yes or start fresh." (`backend/convex/lib/notificationCopy.ts:372`), which breaks the `paeonia-copy` rule against naming the app.
- [ ] `.githooks/pre-commit` triggers the sound check on `ios/Scripts/game-sounds.swift`, which doesn't exist, and misses `ios/Scripts/melodic-sounds.swift`, so a commit that changes only that script skips the check.
- [ ] `StoryChainCache.saveDraft` writes best-effort and doesn't throw, so a rescued Story Chain line can still be lost on a full disk.
