# Follow-up work

## Convex runtime and capacity

The hosted backend runs the pinned `precompiled-2026-11-17-316a9b4` release with packaged jemalloc ([hosted deployment](backend/docs/hosted-deployment.md)). The runtime tools are in `/srv/convex-runtime/source` on `one-s`.

- [ ] Observe Paeonia on `one-s` for at least 48 hours of normal use, deploys and backup cycles. Record memory without file cache, RSS, swap, OOM events, CPU and request errors, and whether memory settles after bursts.
- [ ] Check APNs delivery through the Node action runtime on test devices: foreground, background and terminated app, badges and notification privacy settings.
- [ ] Profile and reduce the broad reads in `badges:get_badges` and the repeated badge preparation across push targets (`backend/convex/lib/badges.ts`, `backend/convex/pushQueue.ts`). Keep exact counts, access checks and notification privacy.
- [ ] Before launch, measure mixed traffic from several couples with realistic histories and devices, to set a capacity budget and find the next bottleneck.
- [ ] Trace the `usage_tracking` message `Failed to find component path despite thresholds being exceeded` to the operation that emits it, and check for an upstream fix.
- [ ] Add an internal mutation that re-queues unfinished `account_deletion_jobs` and `queued` `analytics_deletions` after a restore from an export, which drops every workpool job, and add it to the restore steps in `backend/docs/hosted-deployment.md`.
- [ ] Move to a stable Convex release when one supersedes the pinned one. First build a Paeonia upgrade rehearsal on Postgres: restore the newest dump and copies of the buckets into an isolated stack, then run the old image, the new image and the old one again. `postgres-move.py rehearse-up <image>` only proves the new image imports an export into an empty database. Keep the Postgres and R2 checkpoints consistent, and keep `STORAGE_MAX_INTERMEDIATE_PART_SIZE=5242880`.
