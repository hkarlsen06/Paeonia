import { cronJobs } from "convex/server";
import { internal } from "./_generated/api";

// Every scheduled job lives here, with a comment that says what it does and why it runs this often.
const crons = cronJobs();

// A job that takes more than one mutation schedules its next page itself, and its start skips while
// the last run still has a page waiting (lib/cronRuns.ts). An item that fails is logged and skipped.

// Game presence and chat typing have no cleanup cron: the presence component marks a user
// offline when heartbeats stop. See lib/presence.ts.

// The single reminder for a game turn that waited 72 hours. See gameHooks.ts.
crons.interval("send-due-game-turn-reminders", { minutes: 15 }, internal.gameHooks.send_due_game_turn_reminders, {});

// The partner's game Live Activity. The first activity starts the 30 second checks
// itself (lib/liveActivities.ts), so this only starts them again after a check failed or a restore
// dropped the scheduled one. See liveActivities.ts.
crons.interval("check-game-activities", { minutes: 5 }, internal.liveActivities.check_game_activities, {});

// Ends a running call that lost one member's heartbeat for 90 seconds, and a ringing
// call whose scheduled timeout was lost. A started call schedules the sweep every 15 seconds until no
// call is left, so this only starts it again after a restore, a deploy or a failed run. See calls.ts.
crons.interval("sweep-calls", { minutes: 5 }, internal.calls.sweep_calls, {});

// Queuing a push schedules the drain itself
// (lib/pushDrain.ts), so this only starts one again after a drain died. When nobody queues another
// push first, the pushes left behind wait up to five minutes for it. See push.ts.
crons.interval("revive-push-drain", { minutes: 5 }, internal.pushQueue.revive_push_drain, {});

// Deletes expired report snapshots and their files. Snapshots expire 180 days after the first moderation action.
crons.interval("cleanup-report-snapshots", { hours: 1 }, internal.moderation.cleanup_report_snapshots, {});

// Queues streak reminders up to one hour before a deadline, deduped per streak day, so five minutes is enough.
crons.interval("detect-streak-breaks", { minutes: 5 }, internal.streaks.detect_streak_breaks, {});
crons.interval("enqueue-due-streak-reminders", { minutes: 5 }, internal.streaks.enqueue_due_streak_reminders, {});
// Evening reminders go out within the hour after 19:00 in each partner's zone, deduped per streak day.
crons.interval("enqueue-evening-streak-reminders", { minutes: 5 }, internal.streaks.enqueue_evening_streak_reminders, {});

// The opt-in "question time" reminder. The window after the chosen time is 15 minutes,
// so five-minute runs cover a late run. Deduped per user and local date. See questionTime.ts.
crons.interval("enqueue-question-time-reminders", { minutes: 5 }, internal.questionTime.enqueue_question_time_reminders, {});

// Reminders for birthdays, the anniversary, milestones and countdowns. Each goes out at
// 09:00 on the recipient's clock. The window after that is 30 minutes, so 15-minute runs cover a late
// run. Deduped per user, device and morning. See dateReminders.ts.
crons.interval("enqueue-date-reminders", { minutes: 15 }, internal.dateReminders.enqueue_date_reminders, {});

// Reminds a payer whose free trial ends within the next two days and an hour, so hourly runs are enough.
crons.cron("queue-subscription-trial-reminders", "15 * * * *", internal.storekit.queue_subscription_trial_reminders, {});

// Tells both partners five days before access ends when the payer turned off auto-renew.
// Hourly, deduped per couple and end. See lib/subscriptionNotices.ts.
crons.cron("queue-subscription-ending-reminders", "45 * * * *", internal.storekit.queue_subscription_ending_reminders, {});

// Tells the payer once every half-year that the subscription runs and how to cancel
// (digitalytelsesloven § 33(4)). Daily at 10:20 UTC, deduped per subscription and half-year. See
// lib/subscriptionNotices.ts.
crons.cron("queue-subscription-running-notices", "20 10 * * *", internal.storekit.queue_subscription_running_notices, {});

// Account deletion has no cron. requestAccountDeletion queues the
// Clerk delete as a backgroundWorkpool job that retries itself. See accountDeletion.ts.

// Cleans up couples and invites whose time is over.
// Each run handles one chunk of one couple and schedules the next a second later while a couple is still due.
// A couple whose chunk fails waits behind the others until the next start. See relationshipJobs.ts.
crons.interval(
  "paeonia-cleanup-expired-relationship-content",
  { hours: 1 },
  internal.relationshipJobs.cleanup_expired_relationship_content,
  {},
);
crons.interval(
  "paeonia-purge-deleted-relationship-content",
  { hours: 1 },
  internal.relationshipJobs.purge_deleted_relationship_content,
  {},
);
crons.interval("paeonia-expire-stale-pairing-invites", { hours: 1 }, internal.pairing.expire_stale_pairing_invites, {});
// One reminder to share an invite again when nobody joined within 2 days. It waits out
// the inviter's night, so hourly runs are enough. See pairingReminders.ts.
crons.interval("send-pairing-invite-reminders", { hours: 1 }, internal.pairingReminders.send_pairing_invite_reminders, {});

// Delivers sealed letters whose time has come when their scheduled `deliver_letter`
// was lost, such as after a restore. `deliver_letter` still delivers on time. Each run also
// delivers the letters for the next meeting that a visit has brought on. See letters.ts.
crons.interval("deliver-due-letters", { minutes: 5 }, internal.letters.deliver_due_letters, {});

// Deletes notes whose 24 hours are over, so they are gone and not only hidden.
// Stories have no cleanup cron: they leave Home on the phone after 24 hours and stay in the
// Stories archive. See stories.ts.
crons.interval("delete-expired-notes", { minutes: 15 }, internal.stories.delete_expired_notes, {});

// Expires upload reservations nobody used, then deletes the files queued for deletion. See media.ts.
crons.interval("cleanup-media-storage", { minutes: 5 }, internal.media.cleanup_media_storage, {});
// Queues uploads nobody attached by the end of their grace and failed deletions due
// another try (`orphan_check_at`), and removes uploaded blobs that no media asset references. See media.ts.
crons.interval("sweep-orphan-media-storage", { hours: 6 }, internal.media.sweep_orphan_storage, {});

// Entitlement checks compare
// expires_at to the clock, but queries cannot write, so this persists the lapsed status and sends
// the entitlement_lost sync events. An active row becomes expired, a grace row billing_retry, and a
// billing_retry row expired 60 days after its expires_at. Covers StoreKit transactions and entitlement
// grants, 50 rows per mutation, and a backlog goes on a second later.
crons.interval("expire-stale-entitlements", { minutes: 5 }, internal.storekit.expire_stale_entitlements, {});

// Keeps client_operations, the push outboxes and turned-off devices for 30 days,
// deleting 500 rows per mutation, a second apart. See retention.ts.
crons.interval("prune-expired-rows", { hours: 1 }, internal.retention.prune_expired_rows, {});

// Deletes reports, privacy requests and the admin log after three years, purchase
// records three years after the year of the purchase, ended grants after one year, finished
// invites, the rows of purged couples, and chat presence a day after it went offline. Daily,
// paged. See retention.ts.
crons.cron("prune-kept-records", "40 3 * * *", internal.retention.prune_kept_records, {});

// New in Convex: PostHog keeps usage statistics for years and cannot delete them by age, so this
// deletes everyone it has not heard from in 12 months, early on the 1st of each month. See analytics.ts.
crons.cron("delete-inactive-analytics-persons", "0 4 1 * *", internal.analytics.delete_inactive_analytics_persons, {});

// Expires view-once photos and videos that stayed unopened for 30 days and deletes
// their files. Hourly, 50 per mutation. See viewOnce.ts.
crons.interval("expire-view-once-messages", { hours: 1 }, internal.viewOnce.expire_view_once_messages, {});

// Deletes the files of "Download my data" copies three days after they are ready, and gives
// up on builds that never finished. See dataExport.ts.
crons.interval("expire-data-exports", { hours: 1 }, internal.dataExport.expire_data_exports, {});

export default crons;

// A safety net. Saving a location sharing pause schedules its end. This ends a pause that
// has no job, such as one from a restored backup or saved before the jobs existed. See location.ts.
crons.interval("resume-paused-location-sharing", { minutes: 5 }, internal.location.resume_paused_location_sharing, {});
