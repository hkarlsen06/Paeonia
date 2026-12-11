# Follow-up work

Work that does not block a release. What blocks one is in [the release checklist](docs/release/checklist.md).

## Convex runtime and capacity

The hosted backend runs the pinned stable `precompiled-2026-11-21-cf39368` release with packaged jemalloc ([hosted deployment](docs/backend/operations.md)). The runtime tools are in `/srv/convex-runtime/source` on `down-south`.

- [ ] Observe Paeonia on `down-south` for at least 48 hours of normal use, deploys and backup cycles. Record memory without file cache, RSS, swap, OOM events, CPU and request errors, and whether memory settles after bursts.
- [ ] Check APNs delivery through the Node action runtime on test devices: foreground, background and terminated app, badges and notification privacy settings.
- [ ] Profile and reduce the broad reads in `badges:get_badges` and the repeated badge preparation across push targets (`backend/convex/lib/badges.ts`, `backend/convex/pushQueue.ts`). Keep exact counts, access checks and notification privacy.
- [ ] Trace the `usage_tracking` message `Failed to find component path despite thresholds being exceeded` to the operation that emits it, and check for an upstream fix.
- [ ] Re-queue report snapshot copies left `pending_copy` after a restore, which drops their `backgroundWorkpool` jobs, in `accountDeletion:requeue_after_restore` or beside it. `report_snapshot_assets` has no index on `copy_status` yet.

## Privacy and operations

Known gaps and recurring duties from the GDPR review on 2026-11-21.

- [ ] Move support@ and contact@paeonia.no off iCloud Mail, which has no processing agreement, and update the policy in the same change. Options: Cloudflare Email Routing with an Email Worker that stores mail in Paeonia's backend (replying needs Workers Paid), or Zoho Mail's free plan on zoho.eu, whose agreement may not cover the free plan.
- [ ] Delete support mail 12 months after a conversation ended, as the policy promises. A privacy request's mail stays as long as that request's record.
- [ ] Register Paeonia as an enkeltpersonforetak, then switch `docs/privacy/breach-routine.md` to Datatilsynet's Altinn form.
- [ ] A phone whose account was deleted on another phone and stays closed longer than 15 minutes keeps its data until someone signs in on it. Closing that needs a durable server signal. `docs/privacy/dpia.md` describes the gap.
- [ ] `begin_account_deletion` (`backend/convex/accountDeletion.ts`) reads every media asset the person owns in one mutation. Move that scan into a paged job, like `purge_push_history`, before any account nears Convex's read cap.
- [ ] Give Tidex the same server fixes: root-only database files, the nightly R2 orphan sweep (`/srv/backup/prune-r2-orphans.py`), and container logs in journald.
- [ ] Review `docs/privacy/dpia.md` once a year, and check that Clerk, PostHog and Cloudflare are still on the EU-US Data Privacy Framework list.
