# Follow-up work

Work that does not block a release. What blocks one is in [the release checklist](docs/release/checklist.md).

## Convex runtime and capacity

The hosted backend runs the pinned stable `precompiled-2026-11-21-cf39368` release with packaged jemalloc ([hosted deployment](docs/backend/operations.md)). The runtime tools are in `/srv/convex-runtime/source` on `one-s`.

- [ ] Observe Paeonia on `one-s` for at least 48 hours of normal use, deploys and backup cycles. Record memory without file cache, RSS, swap, OOM events, CPU and request errors, and whether memory settles after bursts.
- [ ] Check APNs delivery through the Node action runtime on test devices: foreground, background and terminated app, badges and notification privacy settings.
- [ ] Profile and reduce the broad reads in `badges:get_badges` and the repeated badge preparation across push targets (`backend/convex/lib/badges.ts`, `backend/convex/pushQueue.ts`). Keep exact counts, access checks and notification privacy.
- [ ] Trace the `usage_tracking` message `Failed to find component path despite thresholds being exceeded` to the operation that emits it, and check for an upstream fix.
- [ ] Add an internal mutation that re-queues unfinished `account_deletion_jobs` and `queued` `analytics_deletions` after a restore from an export, which drops every workpool job, and add it to the restore steps in `docs/backend/operations.md`.

## Privacy and operations

Known gaps and recurring duties from the GDPR review on 2026-11-21.

- [ ] `scripts/local-backend` stops copying the hosted data, which now holds App Review and TestFlight accounts. Seed local backends with the test couple only, so other people's content never lands on a development machine.
- [ ] Move support@ and contact@paeonia.no off iCloud Mail, which has no processing agreement, and update the policy in the same change. Options: Cloudflare Email Routing with an Email Worker that stores mail in Paeonia's backend (replying needs Workers Paid), or Zoho Mail's free plan on zoho.eu, whose agreement may not cover the free plan.
- [ ] Delete support mail 12 months after a conversation ended, as the policy promises. A privacy request's mail stays as long as that request's record.
- [ ] Register Paeonia as an enkeltpersonforetak, then switch `docs/privacy/breach-routine.md` to Datatilsynet's Altinn form.
- [ ] A phone whose account was deleted on another phone and stays closed longer than 15 minutes keeps its data until someone signs in on it. Closing that needs a durable server signal. `docs/privacy/dpia.md` describes the gap.
- [ ] `begin_account_deletion` (`backend/convex/accountDeletion.ts`) reads every media asset the person owns in one mutation. Move that scan into a paged job, like `purge_push_history`, before any account nears Convex's read cap.
- [ ] Give Tidex the same server fixes: root-only database files, the nightly R2 orphan sweep (`/srv/backup/prune-r2-orphans.py`), and container logs in journald.
- [ ] Review `docs/privacy/dpia.md` once a year, and check that Clerk, PostHog and Cloudflare are still on the EU-US Data Privacy Framework list.
