import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { MutationCtx } from "./_generated/server";
import { internalMutation } from "./_generated/server";
import { ONE_OFF_KEEP_MS, nextOccurrenceMs } from "./lib/callPlans";
import { getByUuid } from "./lib/db";

// A deletion with more rows than one mutation may delete goes on in scheduled jobs, and so does one
// that waits for a time. A database restore drops those jobs. `accountDeletion:requeue_after_restore`
// starts this walk, which queues each lost job again from the rows the deletion left. Every job
// checks for itself what it may delete, so running one twice, or for a deletion that had finished,
// changes nothing. `media:recheck_files_after_restore` does the same for the files.

/** Reads one page from `cursor`, queues its cleanups and returns the next cursor, or null at the end. */
type Step = (ctx: MutationCtx, cursor: string | null) => Promise<string | null>;

// The server allows 4 MiB of writes a second for everything, and one account can have four jobs
// deleting pages at once.
const ACCOUNT_PAGE = 5;
const ROW_PAGE = 100;
// Reads one packet of up to 32 KB for each grant.
const GRANT_PAGE = 50;
const PAGE_GAP_MS = 1000;

const STEPS: Step[] = [
  /** The pages of a deleted account's rows. They include its device keys, so `purge_deleted_user_rows` checks the job again. */
  async (ctx, cursor) => {
    const jobs = await ctx.db.query("account_deletion_jobs").paginate({ cursor, numItems: ACCOUNT_PAGE });
    for (const { user_id, status } of jobs.page) {
      await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_push_history, {
        user_id, table: "notification_outbox", cursor: null,
      });
      // The rest starts when the deletion completes, so an unfinished one still has it to come.
      if (status !== "completed") continue;
      await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_deleted_user_rows, { user_id, step: 0 });
      await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_deleted_user_invites, { user_id });
      await ctx.scheduler.runAfter(0, internal.retention.delete_user_client_operations, { p_user_id: user_id });
    }
    return jobs.isDone ? null : jobs.continueCursor;
  },
  /** Reactions in a chat that was deleted with its memory, note or private topic. */
  async (ctx, cursor) => {
    const reactions = await ctx.db
      .query("reactions")
      .withIndex("by_target_kind_target_id_user_id", (q) => q.eq("target_kind", "thread_message"))
      .paginate({ cursor, numItems: ROW_PAGE });
    for (const reaction of reactions.page) {
      const message = await getByUuid(ctx, "thread_messages", reaction.target_id);
      const thread = message && (await getByUuid(ctx, "conversation_threads", message.thread_id));
      if (thread?.deleted_at !== undefined) await ctx.db.delete(reaction._id);
    }
    return reactions.isDone ? null : reactions.continueCursor;
  },
  /**
   * History keys a newer grant replaced. Pages nobody claimed still have an expiry, which the
   * hourly retention job handles. `prune_grant` keeps the grants an account uses.
   */
  async (ctx, cursor) => {
    let grant = cursor ?? "";
    for (let count = 0; count < GRANT_PAGE; count += 1) {
      const page = await ctx.db
        .query("encryption_history_pages")
        .withIndex("by_grant_page", (q) => q.gt("grant_id", grant))
        .first();
      if (!page) return null;
      grant = page.grant_id;
      if (page.expires_at === undefined) await ctx.scheduler.runAfter(0, internal.encryptionHistory.prune_grant, { id: grant });
    }
    return grant;
  },
  async (ctx, cursor) => {
    const choices = await ctx.db.query("partner_check_choices").paginate({ cursor, numItems: ROW_PAGE });
    for (const choice of choices.page) {
      await ctx.scheduler.runAt(Date.parse(choice.expires_at), internal.partnerChecks.expire, { row: choice._id });
    }
    return choices.isDone ? null : choices.continueCursor;
  },
  async (ctx, cursor) => {
    const locators = await ctx.db.query("typed_invite_locators").paginate({ cursor, numItems: ROW_PAGE });
    for (const inviteId of new Set(locators.page.map((locator) => locator.invite_id))) {
      const invite = await getByUuid(ctx, "pairing_invites", inviteId);
      if (invite) await ctx.scheduler.runAt(Date.parse(invite.expires_at), internal.typedInvites.expire, { invite_id: inviteId });
    }
    return locators.isDone ? null : locators.continueCursor;
  },
  /** One-off call plans, which go `ONE_OFF_KEEP_MS` after their time. */
  async (ctx, cursor) => {
    const plans = await ctx.db.query("call_plans").paginate({ cursor, numItems: ROW_PAGE });
    for (const plan of plans.page) {
      const time = plan.repeat === "once" ? nextOccurrenceMs(plan, 0) : null;
      if (time === null) continue;
      await ctx.scheduler.runAt(time + ONE_OFF_KEEP_MS, internal.callPlans.remove_one_off_plan, {
        plan_id: plan.id, revision: plan.revision,
      });
    }
    return plans.isDone ? null : plans.continueCursor;
  },
];

export const resume_record_cleanups = internalMutation({
  args: { step: v.number(), cursor: v.union(v.null(), v.string()) },
  handler: async (ctx, { step, cursor }) => {
    const next = await STEPS[step](ctx, cursor);
    const nextStep = next === null ? step + 1 : step;
    if (nextStep < STEPS.length) {
      await ctx.scheduler.runAfter(PAGE_GAP_MS, internal.restore.resume_record_cleanups, { step: nextStep, cursor: next });
    } else console.log("resume_record_cleanups finished");
  },
});
