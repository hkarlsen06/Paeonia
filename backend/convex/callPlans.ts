import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internal } from "./_generated/api";
import { internalMutation } from "./_generated/server";
import { coupleHasEntitledMember, getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import {
  nextOccurrenceMs,
  occurrenceDate,
  ONE_OFF_KEEP_MS,
  parseLocalTime,
  reminderAtMs,
  scheduleNext,
  scheduleReminder,
  type PlanTiming,
} from "./lib/callPlans";
import type { ReaderCtx } from "./lib/db";
import { getByUuid } from "./lib/db";
import { coupleChatDeepLink } from "./lib/deepLinks";
import { encryptionRequired, refuseEncryption } from "./lib/encryption";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { dateArg, optionalUuidArg, timestampArg, uuidArg } from "./lib/ids";
import { shownPartnerTimeZone } from "./lib/locationPause";
import { enqueueNotificationForUser } from "./lib/notifications";
import { protectedText } from "./lib/planProtection";
import { consumeRateLimit } from "./lib/rateLimits";
import { charLength } from "./lib/text";
import { addMs, isValidTimeZone, nowIso } from "./lib/time";

// Planned calls (docs/features/calling.md). Either partner saves, skips or deletes a couple's plan. A
// reminder job, scheduled for each next time, sends both partners a time-sensitive "Time to call"
// alert with a Call action and schedules the one after. The time math is in lib/callPlans.ts.

/** The most plans one couple keeps. */
const MAX_PLANS_PER_COUPLE = 10;
const MAX_TITLE_LENGTH = 40;
/** APNs drops a reminder this long after its time, and the phone takes it down. */
const REMINDER_STALE_MS = 30 * 60_000;

type PlanArgs = {
  p_title?: string | null;
  p_repeat: "weekly" | "once";
  p_local_time: string;
  p_time_zone_id: string;
  p_weekday?: number | null;
  p_date?: string | null;
};

/**
 * A plan as `viewerId` reads it. The plan's local time, day and zone are on the clock of the person
 * who saved it, so the partner gets them only while that person's zone is shown
 * (`shownPartnerTimeZone`). Without them the app shows `next_at` on its own clock.
 */
function planView(plan: Doc<"call_plans">, viewerId: string, saverZoneShown: boolean) {
  const own = plan.saved_by_user_id === viewerId;
  const local = own || saverZoneShown;
  return {
    plan_id: plan.id,
    title: plan.title ?? null,
    ...(plan.title_revision !== undefined && { title_revision: plan.title_revision }),
    repeat: plan.repeat,
    next_at: plan.next_at ?? null,
    last_occurrence_at: plan.last_occurrence_at ?? null,
    talked_occurrence_at: plan.talked_occurrence_at ?? null,
    talked_seconds: plan.talked_seconds ?? null,
    from_ask: plan.source_message_id !== undefined,
    saved_by_me: own,
    local_time: local ? plan.local_time : null,
    weekday: local ? plan.weekday ?? null : null,
    date: local ? plan.date ?? null : null,
    time_zone_id: local ? plan.time_zone_id : null,
    revision: plan.revision,
  };
}

async function viewFor(ctx: ReaderCtx, plan: Doc<"call_plans">, viewerId: string) {
  const shown = plan.saved_by_user_id !== viewerId &&
    (await shownPartnerTimeZone(ctx, plan.couple_id, plan.saved_by_user_id)) !== null;
  return planView(plan, viewerId, shown);
}

/** The plan in the caller's couple, or a failure that says nothing about other couples' plans. */
async function requireCouplePlan(ctx: ReaderCtx, coupleId: string, planId: string): Promise<Doc<"call_plans">> {
  const plan = await getByUuid(ctx, "call_plans", planId);
  if (!plan || plan.couple_id !== coupleId) return fail("P0002", "call plan not found");
  return plan;
}

/** The timing a save asks for, checked. */
function timingOf(args: PlanArgs): PlanTiming {
  if (!parseLocalTime(args.p_local_time)) return fail("22023", "local time must be HH:MM");
  if (!isValidTimeZone(args.p_time_zone_id)) return fail("22023", "time zone not recognized");
  if (args.p_repeat === "weekly") {
    const weekday = args.p_weekday;
    if (typeof weekday !== "number" || !Number.isInteger(weekday) || weekday < 0 || weekday > 6) {
      return fail("22023", "weekday must be 0 to 6");
    }
    return { repeat: "weekly", local_time: args.p_local_time, time_zone_id: args.p_time_zone_id, weekday, skipped_dates: [] };
  }
  if (args.p_date == null) return fail("22023", "date is required");
  return {
    repeat: "once",
    local_time: args.p_local_time,
    time_zone_id: args.p_time_zone_id,
    date: dateArg(args.p_date),
    skipped_dates: [],
  };
}

function cleanTitle(title: string | null | undefined): string | undefined {
  const text = (title ?? "").trim();
  if (text === "") return undefined;
  if (text.startsWith("p1.")) return refuseEncryption();
  if (charLength(text) > MAX_TITLE_LENGTH) return fail("23514", "call plan title is too long");
  return text;
}

const sameTiming = (a: PlanTiming, b: PlanTiming) =>
  a.repeat === b.repeat && a.local_time === b.local_time && a.time_zone_id === b.time_zone_id &&
  a.weekday === b.weekday && a.date === b.date;

/**
 * Saves a plan with the id the app proposes: a new one, or new settings for one of the couple's.
 * `p_local_time` ("HH:MM") is on the saver's clock in `p_time_zone_id`, on `p_weekday` (0 for
 * Sunday) every week or on `p_date` once. A changed time clears the skipped dates. Every save
 * raises the revision, so the old reminder job does nothing, and a reminder already sent for a time
 * is not sent again (`send_plan_reminder`'s dedupe key). Fails with 42501 outside an entitled couple.
 */
export const save_call_plan = readerMutation("callPlans:save_call_plan", {
  args: {
    p_plan_id: v.string(),
    p_title: v.optional(v.union(v.null(), v.string())),
    p_repeat: v.union(v.literal("weekly"), v.literal("once")),
    p_local_time: v.string(),
    p_time_zone_id: v.string(),
    p_weekday: v.optional(v.union(v.null(), v.number())),
    p_date: v.optional(v.union(v.null(), v.string())),
    /** The id an encrypted account sealed `p_title` for, new for each save. The plan has no client operation. */
    p_title_revision: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    await consumeRateLimit(ctx, "contentEdit", userId);
    const planId = uuidArg(args.p_plan_id);
    const timing = timingOf(args);
    // The time stays readable, because the server sends the reminder. The title never goes into it.
    const encrypted = await encryptionRequired(ctx, userId);
    const sealedTitle = encrypted && args.p_title != null ? args.p_title : undefined;
    const titleRevision = optionalUuidArg(args.p_title_revision);
    if ((sealedTitle === undefined) !== (titleRevision === undefined)) return refuseEncryption();
    const title = sealedTitle === undefined ? cleanTitle(args.p_title) : await protectedText(
      ctx, { encrypted, userId, coupleId }, sealedTitle,
      { kind: "call_plan_title", object: planId, revision: titleRevision!, maxCodePoints: MAX_TITLE_LENGTH },
      (value) => value,
    );
    const now = nowIso();
    const existing = await getByUuid(ctx, "call_plans", planId);
    if (existing && existing.couple_id !== coupleId) return fail("P0002", "call plan not found");
    if (existing) {
      const same = sameTiming(existing, timing);
      await ctx.db.patch(existing._id, {
        ...timing,
        skipped_dates: same ? existing.skipped_dates : [],
        // A one-off plan from an ask keeps its exact time while its local time stays.
        at: same ? existing.at : undefined,
        weekday: timing.weekday,
        date: timing.date,
        title,
        title_revision: titleRevision,
        saved_by_user_id: userId,
        revision: existing.revision + 1,
        updated_at: now,
      });
    } else {
      const count = (await ctx.db.query("call_plans").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).collect()).length;
      if (count >= MAX_PLANS_PER_COUPLE) return fail("23514", "too many call plans");
      await ctx.db.insert("call_plans", {
        id: planId,
        couple_id: coupleId,
        title,
        title_revision: titleRevision,
        ...timing,
        created_by_user_id: userId,
        saved_by_user_id: userId,
        revision: 1,
        created_at: now,
        updated_at: now,
      });
    }
    const plan = (await getByUuid(ctx, "call_plans", planId))!;
    await scheduleNext(ctx, plan);
    return planView((await getByUuid(ctx, "call_plans", planId))!, userId, false);
  },
});

/**
 * Skips one time of a weekly plan, named by its instant (`next_at` or a later time the app worked
 * out), so the partner needs no time zone to skip. Its reminder does not go, and the plan moves on.
 */
export const skip_call_plan = readerMutation("callPlans:skip_call_plan", {
  args: { p_plan_id: v.string(), p_occurs_at: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    await consumeRateLimit(ctx, "contentEdit", userId);
    const plan = await requireCouplePlan(ctx, coupleId, uuidArg(args.p_plan_id));
    if (plan.repeat !== "weekly") return fail("23514", "only a weekly plan can skip a time");
    const date = occurrenceDate(plan, Date.parse(timestampArg(args.p_occurs_at)));
    if (!plan.skipped_dates.includes(date)) {
      // Dates that passed are of no use any more, so the list stays short.
      const today = occurrenceDate(plan, Date.now());
      const skipped = [...plan.skipped_dates.filter((day) => day >= today), date].sort();
      await ctx.db.patch(plan._id, { skipped_dates: skipped, revision: plan.revision + 1, updated_at: nowIso() });
      await scheduleNext(ctx, (await getByUuid(ctx, "call_plans", plan.id))!);
    }
    return await viewFor(ctx, (await getByUuid(ctx, "call_plans", plan.id))!, userId);
  },
});

/** Deletes one of the couple's plans. Deleting one that is gone changes nothing. */
export const delete_call_plan = mutation({
  args: { p_plan_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    const plan = await getByUuid(ctx, "call_plans", uuidArg(args.p_plan_id));
    if (plan && plan.couple_id !== coupleId) return fail("P0002", "call plan not found");
    if (plan) await ctx.db.delete(plan._id);
    return null;
  },
});

/**
 * The couple's plans as the caller reads them, soonest first, with the partner's time zone while
 * they share their location, for "(14:00 for Robin)". It reads no clock: the app decides from its
 * own whether the last time or the next one shows.
 */
export const get_call_plans = readerQuery("callPlans:get_call_plans", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const plans = await ctx.db.query("call_plans").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).collect();
    const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
    const partnerZone = partner === undefined ? null : await shownPartnerTimeZone(ctx, coupleId, partner.user_id);
    const views = plans.map((plan) => planView(plan, userId, partnerZone !== null && plan.saved_by_user_id === partner?.user_id));
    views.sort((a, b) => (a.next_at ?? "~").localeCompare(b.next_at ?? "~") || a.plan_id.localeCompare(b.plan_id));
    return { plans: views, partner_time_zone_id: partnerZone };
  },
});

/**
 * The reminder for one time of a plan. It does nothing when the plan changed since it was scheduled
 * (`revision`), moved on, was deleted, or its couple ended. While the couple has no access, or the
 * time was skipped or already talked, it sends nothing and moves on. Otherwise it sends each
 * partner one time-sensitive reminder, then schedules the next time. A one-off plan goes
 * `ONE_OFF_KEEP_MS` after its time.
 */
export const send_plan_reminder = internalMutation({
  args: { plan_id: v.string(), revision: v.number(), occurs_at: v.string() },
  handler: async (ctx, args) => {
    const plan = await getByUuid(ctx, "call_plans", args.plan_id);
    if (!plan || plan.revision !== args.revision || plan.next_at !== args.occurs_at) return null;
    const couple = await getByUuid(ctx, "couples", plan.couple_id);
    if (!couple || couple.status !== "active") return null;
    const occurrence = Date.parse(args.occurs_at);
    const skipped = plan.skipped_dates.includes(occurrenceDate(plan, occurrence));
    const talked = plan.talked_occurrence_at === args.occurs_at;
    if (!skipped && !talked && (await coupleHasEntitledMember(ctx, plan.couple_id))) {
      const members = await listActiveMembers(ctx, plan.couple_id);
      for (const member of members) {
        const partner = members.find((other) => other.user_id !== member.user_id);
        if (!partner) continue;
        await enqueueNotificationForUser(ctx, {
          recipient_user_id: member.user_id,
          kind: "call_plan_reminder",
          payload: {
            type: "call_plan_reminder",
            couple_id: plan.couple_id,
            actor_user_id: partner.user_id,
            route: "chat",
            deeplink: coupleChatDeepLink,
            plan_id: plan.id,
            occurs_at: args.occurs_at,
            at_time: reminderAtMs(plan, occurrence) === occurrence,
            expires_at: addMs(args.occurs_at, REMINDER_STALE_MS),
          },
          // Without the revision, so saving the plan again, even unchanged, never sends a time's
          // reminder twice. A changed time is another occurrence and reminds again.
          dedupe_key: `call_plan:${plan.id}:${args.occurs_at}`,
          apns_push_type: "alert",
          apns_collapse_id: `call_plan:${plan.id}`,
          scheduled_for: nowIso(),
        });
      }
    }
    const next = plan.repeat === "weekly" ? nextOccurrenceMs(plan, occurrence) : null;
    await ctx.db.patch(plan._id, {
      last_occurrence_at: args.occurs_at,
      next_at: next === null ? undefined : new Date(next).toISOString(),
    });
    if (next !== null) {
      await scheduleReminder(ctx, plan.id, plan.revision, plan.repeat, next);
    } else if (plan.repeat === "once") {
      await ctx.scheduler.runAt(occurrence + ONE_OFF_KEEP_MS, internal.callPlans.remove_one_off_plan, {
        plan_id: plan.id,
        revision: plan.revision,
      });
    }
    return null;
  },
});

/** Deletes a one-off plan once its time is `ONE_OFF_KEEP_MS` past, unless it was saved again since. */
export const remove_one_off_plan = internalMutation({
  args: { plan_id: v.string(), revision: v.number() },
  handler: async (ctx, args) => {
    const plan = await getByUuid(ctx, "call_plans", args.plan_id);
    if (plan?.repeat === "once" && plan.revision === args.revision) await ctx.db.delete(plan._id);
    return null;
  },
});
