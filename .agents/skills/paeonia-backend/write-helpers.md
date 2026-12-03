# Write helpers

Convex has no triggers. A table with side effects on write gets write helpers in its owning `lib/` file or module, and other code calls them instead of `ctx.db.insert`, `patch` or `delete` directly.

- Patches that write `updated_at` go through `withUpdatedAt` or `withTouch` (which also bumps `revision`). Do not hand-write `updated_at`.
- Call `assertNoPendingAccountDeletion(ctx, userId)` before writing a table that a pending account deletion guards, and `tombstoneReportTargets` before deleting a reportable row. A write that takes away a media reference calls a `queue*IfOrphaned` helper (`lib/mediaOrphans.ts`).
- After writing `user_devices`, call `refreshStreakAfterDeviceTimeZoneChange`. After changing `profiles.time_zone_id`, call `refreshStreakAfterProfileTimeZoneChange`. After a memory insert, call `enqueueMemoryCreatedNotification`. After a story insert, call `enqueueStoryPostedNotification`. After a widget revision insert, call `enqueueWidgetUpdateAlert`.
- A day that ended stays what it was for the streak. Date every together day with `dayOf` on `streakClock`, write only today or later, and call `keepVisitDays` before any write that changes a visit's dates or deletes it.
- `readCoupleStreak` is the pure streak reader for queries. `getCoupleStreakForCouple` first persists a break with `detectStreakBreak`, so call it only from a mutation. The streak cron and `applyStreakRestore` persist breaks, so `restorable_count` is stored before a restore needs it.
- Every rate limit is an entry in `LIMITS` (`lib/rateLimits.ts`), taken with `consumeRateLimit`.
- Every read and serve of a media asset checks `isUsableMediaAsset` (`lib/mediaAssetState.ts`). `GET /media` also refuses a couple's asset once the couple is no longer active, so a link signed before a relationship ended stops working with it.
- Close a report through `moderation:apply_report_moderation_action`, with `dismiss` when nothing needs doing. It sets `resolved_at`, which the three-year cleanup counts from, and gives the snapshot its 180 days.
- `lib/search.ts` holds the content search's text rules. Search indexes find candidates by word prefix, and code applies the access rules the app's own screens apply, so a new searchable thing needs both.
- Convex storage URLs never expire, which is why media links are signed with `PAEONIA_MEDIA_URL_SECRET` and built from `CONVEX_SITE_URL`.
- Code that deletes a finalized file's storage calls `releaseStoredMediaBytes`, so the owner's quota in `media_storage_usage` stays right.
- Push delivery and outside calls run on workpools (`lib/notifications.ts`, `lib/backgroundWorkpool.ts`, `lib/analyticsDeletions.ts`, `lib/dataExportWorkpool.ts`), never on a cron that polls. Work nothing in the app will finish by itself, such as an account deletion that ran out of tries, must show up in `admin:operator_inbox`.
- No record is kept without an end date. A new table that holds personal data gets its end in the same change: a delete where the thing ends, or a step in `prune_kept_records` or `prune_expired_rows` (`retention.ts`) with a test of the cutoff in `retention.test.ts`. When a person would ask about the new period, update the privacy policy (marketing legal dictionaries) and the export README (`lib/dataExportReadme.ts`) too.
