import type { WithoutSystemFields } from "convex/server";
import type { Doc } from "../_generated/dataModel";
import { coupleHasEntitledMember, listActiveMembers } from "./access";
import { findCoupleDayAt, getOrCreateCoupleDayAt } from "./coupleDays";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid, withUpdatedAt } from "./db";
import { checkViolation, fail } from "./errors";
import { newUuid } from "./ids";
import { jsonbByteLength } from "./json";
import {
  enqueueLockScreenRefreshForPartner,
  enqueueLockScreenRefreshForUser,
  enqueueNotificationForUser,
  LOCK_SCREEN_GAME_DELAY_SECONDS,
  LOCK_SCREEN_REFRESH_DELAY_SECONDS,
} from "./notifications";
import {
  brokenStreakDeadlines,
  firstActivityOfDay,
  freezeCoversGap,
  freezeReadyAt,
  freezeReadyBy,
  frozenDeadlineAt,
  getCoupleDayStreakQualifiedAt,
  MIN_PROTECTED_STREAK,
  nextEveningReminderAt,
  resolveMemberStreakTimeZone,
  resolveNextActivityDeadlineAt,
} from "./streakDeadlines";
import { scheduleDailyReminders } from "./reminderTimes";
import { addDaysToDate, addHours, localDateOf, nowIso, zonedLocalToUtcMs } from "./time";
import {
  dayEnd,
  dayOf,
  nextNeededDay,
  readTogetherDays,
  restRetiredOn,
  restSpan,
  TOGETHER_LOOKBACK_DAYS,
  type TogetherDays,
} from "./together";

export const ACTIVITY_KINDS = [
  "daily_answer_submitted",
  "widget_drawing_saved",
  "memory_created",
  "memory_updated",
  "thread_message_sent",
  "game_turn_completed",
  "topic_answer_submitted",
  "call_completed",
] as const;
export type ActivityKind = (typeof ACTIVITY_KINDS)[number];

async function getStreakState(ctx: ReaderCtx, coupleId: string): Promise<Doc<"streak_states"> | null> {
  return await ctx.db
    .query("streak_states")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .unique();
}

type StreakFields = Omit<WithoutSystemFields<Doc<"streak_states">>, "couple_id" | "updated_at" | "evening_reminder_at">;

/**
 * Every write of a streak row goes through `insertStreak` or `patchStreak`, so the row's
 * `evening_reminder_at` follows the deadline it is about.
 */
async function insertStreak(ctx: WriterCtx, coupleId: string, fields: StreakFields): Promise<void> {
  const row = { couple_id: coupleId, ...fields };
  await ctx.db.insert("streak_states", {
    ...withUpdatedAt(row),
    evening_reminder_at: await nextEveningReminderAt(ctx, row, nowIso()),
  });
}

/**
 * Skips a change that leaves every field as it was. Each chat message and game move of a day that
 * already counts lands here, and writing the row reruns every live query that reads the streak on both phones.
 */
async function patchStreak(ctx: WriterCtx, state: Doc<"streak_states">, change: Partial<StreakFields>): Promise<void> {
  if ((Object.keys(change) as (keyof StreakFields)[]).every((field) => change[field] === state[field])) return;
  const next = { ...state, ...change };
  const reminderMoved =
    next.next_activity_deadline_at !== state.next_activity_deadline_at || next.restorable_count !== state.restorable_count;
  await ctx.db.patch(
    state._id,
    withUpdatedAt(reminderMoved ? { ...change, evening_reminder_at: await nextEveningReminderAt(ctx, next, nowIso()) } : change),
  );
}

/**
 * Stores when the couple's next evening streak reminder is due, for a change the row does not
 * show: a partner's zone moved, or a run handled the reminders due at `now` (`handled`).
 */
export async function scheduleEveningReminder(ctx: WriterCtx, coupleId: string, now = nowIso(), handled = false): Promise<void> {
  const state = await getStreakState(ctx, coupleId);
  if (!state) return;
  const at = await nextEveningReminderAt(ctx, state, now, handled);
  if (at !== state.evening_reminder_at) await ctx.db.patch(state._id, { evening_reminder_at: at });
}

/**
 * What a broken streak of MIN_PROTECTED_STREAK or more leaves behind: its count and last qualified
 * date, free to win back until `save_deadline` and for a purchase until `restore_deadline`.
 */
type StreakOffer = Pick<
  Doc<"streak_states">,
  "restorable_count" | "restorable_through_date" | "save_deadline" | "restore_deadline"
>;

const NO_OFFER: StreakOffer = {
  restorable_count: 0,
  restorable_through_date: undefined,
  save_deadline: undefined,
  restore_deadline: undefined,
};

function offerOf(state: StreakOffer): StreakOffer {
  return {
    restorable_count: state.restorable_count,
    restorable_through_date: state.restorable_through_date,
    save_deadline: state.save_deadline,
    restore_deadline: state.restore_deadline,
  };
}

/** The offer of a streak of `count` days through `lastQualifiedDate` that broke at `breakDeadline`. */
async function offerFor(
  ctx: ReaderCtx,
  coupleId: string,
  count: number,
  lastQualifiedDate: string | undefined,
  breakDeadline: string,
): Promise<StreakOffer> {
  const { saveDeadline, restoreDeadline } = await brokenStreakDeadlines(ctx, coupleId, breakDeadline);
  return {
    restorable_count: count,
    restorable_through_date: lastQualifiedDate,
    save_deadline: saveDeadline,
    restore_deadline: restoreDeadline,
  };
}

/**
 * How together days (`lib/together.ts`) move the days a streak needs. `last` is the date its last
 * qualifying moment is on, on the streak's clock, and `needed` holds the first NEEDED_DAYS days
 * after it that do not rest it: the deadline's day, the freeze's, then a break's save day and its
 * two restore days.
 */
type Rests = { days: TogetherDays; last: string; needed: readonly string[] };

const NEEDED_DAYS = 5;

/**
 * The couple's together days that a streak whose last qualified date is `lastQualifiedDate` can
 * need. A couple day follows the profiles, and its date can be two days ahead of the phones'
 * streak clock (UTC+14 and UTC-12). Skip the history once even its next day cannot rest.
 */
async function togetherDaysAfter(
  ctx: ReaderCtx,
  coupleId: string,
  lastQualifiedDate: string | undefined,
): Promise<TogetherDays | null> {
  if (lastQualifiedDate === undefined) return null;
  const retiredOn = await restRetiredOn(ctx);
  if (retiredOn !== null && lastQualifiedDate > retiredOn) return null;
  return readTogetherDays(ctx, coupleId, addDaysToDate(lastQualifiedDate, -TOGETHER_LOOKBACK_DAYS), retiredOn);
}

/**
 * The rests after a day that qualified at `qualifiedAt`, or null when every one of the NEEDED_DAYS
 * days after it needs both partners. Every deadline is then the base's own, worked out the base's way.
 */
function restsAfter(days: TogetherDays | null, qualifiedAt: string): Rests | null {
  if (days === null) return null;
  const last = dayOf(days.clock, qualifiedAt);
  const needed: string[] = [];
  for (let date = last; needed.length < NEEDED_DAYS; needed.push(date)) date = nextNeededDay(days, date);
  return needed[NEEDED_DAYS - 1] === addDaysToDate(last, NEEDED_DAYS) ? null : { days, last, needed };
}

/**
 * `deadline`, or the end of needed day `index` when that is later. The base counts each partner's
 * next day from the moment both showed up, which in far-apart zones can run past the end of the
 * needed day, so a together day never brings a deadline earlier.
 */
function notBefore(deadline: string, rests: Rests | null, index: number): string {
  if (rests === null) return deadline;
  const end = dayEnd(rests.days.clock, rests.needed[index]);
  return end > deadline ? end : deadline;
}

/**
 * The offer of a streak that broke on needed day 0 of `rests`, or on day 1 when a freeze covered
 * day 0, as it stands now. Its stored save and restore deadlines move to the end of the needed day
 * each falls on, so a save day or restore day that a later visit or meeting makes a together day
 * moves to the next day apart. The break itself stays.
 */
function offerNow(offer: StreakOffer, rests: Rests | null, frozen: boolean): StreakOffer {
  if (rests === null || offer.save_deadline === undefined || offer.restore_deadline === undefined) return offer;
  const saveDay = frozen ? 2 : 1;
  return {
    ...offer,
    save_deadline: notBefore(offer.save_deadline, rests, saveDay),
    restore_deadline: notBefore(offer.restore_deadline, rests, saveDay + 2),
  };
}

/**
 * The offer `state` holds, as it stands now (`offerNow`). An offer kept for an older streak, after
 * a new one began, stays as stored.
 */
async function currentOffer(
  ctx: ReaderCtx,
  state: Doc<"streak_states">,
  days: TogetherDays | null,
): Promise<StreakOffer> {
  const offer = offerOf(state);
  if (days === null || state.restorable_through_date !== state.last_qualified_date) return offer;
  const qualifiedAt = await getCoupleDayStreakQualifiedAt(ctx, state.couple_id, state.last_qualified_couple_day_id);
  if (qualifiedAt === null) return offer;
  return offerNow(offer, restsAfter(days, qualifiedAt), freezeCoversGap(state, qualifiedAt));
}

/**
 * True when the broken streak can still come back at `at`, free or bought. An offer without both
 * deadlines is no offer, so no read shows one that `applyStreakRestore` would refuse.
 */
function offerOpenAt(
  offer: StreakOffer,
  at: string,
): offer is StreakOffer & { save_deadline: string; restore_deadline: string } {
  return (
    offer.restorable_count > 0 &&
    offer.save_deadline !== undefined &&
    offer.restore_deadline !== undefined &&
    at < offer.restore_deadline
  );
}

/** True when the broken streak can be bought back at `at`: its offer is open and the free save day has ended. */
function purchaseOpenAt(offer: StreakOffer, at: string): boolean {
  return offerOpenAt(offer, at) && at >= offer.save_deadline;
}

/**
 * True when the streak that ends on the last qualified day already broke and its offer is stored.
 * While the offer is open, both partners can start a new streak. Its days move the last qualified
 * day past `restorable_through_date`, and `current_count` then counts only them.
 */
export function isStoredBreak(
  state: Pick<Doc<"streak_states">, "restorable_count" | "restorable_through_date" | "last_qualified_date">,
): boolean {
  return state.restorable_count > 0 && state.last_qualified_date === state.restorable_through_date;
}

/**
 * Records an auditable activity event
 * and advances the shared streak once both partners have contributed to the
 * couple day. Returns the event id (the existing id when the dedupe key repeats).
 */
export async function applyCoupleActivity(
  ctx: WriterCtx,
  args: {
    couple_id: string;
    user_id: string;
    couple_day_id: string;
    activity_kind: string;
    occurred_at?: string | null;
    dedupe_key: string | null | undefined;
    metadata?: Record<string, unknown> | null;
  },
): Promise<string> {
  const coupleId = args.couple_id;
  if (!(ACTIVITY_KINDS as readonly string[]).includes(args.activity_kind)) {
    fail("23514", "couple activity kind is not supported");
  }
  const occurredAt = args.occurred_at ?? nowIso();
  const dedupeKey = args.dedupe_key?.trim() ?? "";
  if (dedupeKey.length < 1 || dedupeKey.length > 240) {
    fail("23514", "couple activity dedupe key is required");
  }
  const metadata = args.metadata ?? {};

  const coupleDay = await getByUuid(ctx, "couple_days", args.couple_day_id);
  if (!coupleDay || coupleDay.couple_id !== coupleId) {
    fail("23514", "couple activity day is invalid");
  }

  const couple = await getByUuid(ctx, "couples", coupleId);
  const member = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", args.user_id))
    .unique();
  if (!couple || couple.status !== "active" || member?.status !== "active") {
    fail("23514", "couple activity user must be an active couple member");
  }

  const duplicate = await ctx.db
    .query("couple_activity_events")
    .withIndex("by_dedupe_key", (q) => q.eq("dedupe_key", dedupeKey))
    .unique();
  if (duplicate) {
    return duplicate.id;
  }
  if (jsonbByteLength(metadata) > 2048) {
    checkViolation("couple_activity_events", "couple_activity_events_metadata_check");
  }
  const eventId = newUuid();
  const firstToday = (await firstActivityOfDay(ctx, args.couple_day_id, args.user_id)) === null;
  await ctx.db.insert("couple_activity_events", {
    id: eventId,
    couple_id: coupleId,
    user_id: args.user_id,
    couple_day_id: args.couple_day_id,
    activity_kind: args.activity_kind as ActivityKind,
    occurred_at: occurredAt,
    dedupe_key: dedupeKey,
    metadata,
    created_at: nowIso(),
  });

  // The partner's Lock Screen widgets show the streak halves, the daily question and whose turn it is.
  // A day's first event from this user flips their streak half. Answers and game turns change the
  // other two. Other events (a chat message) change nothing there, so they queue no push.
  // A game turn that changes only "your move" waits in the slower games lane.
  if (firstToday || args.activity_kind === "daily_answer_submitted") {
    await enqueueLockScreenRefreshForPartner(ctx, {
      couple_id: coupleId,
      actor_user_id: args.user_id,
      delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
    });
  } else if (args.activity_kind === "game_turn_completed") {
    await enqueueLockScreenRefreshForPartner(ctx, {
      couple_id: coupleId,
      actor_user_id: args.user_id,
      delay_seconds: LOCK_SCREEN_GAME_DELAY_SECONDS,
      lane: "games",
    });
  }

  const qualifiedAt = await getCoupleDayStreakQualifiedAt(ctx, coupleId, args.couple_day_id);
  // One person can contribute more than once, but no streak state changes until
  // the other active member has also shown up during this couple day.
  if (qualifiedAt === null) {
    return eventId;
  }

  const existing = await getStreakState(ctx, coupleId);
  const lastDate = existing?.last_qualified_date;
  const days = await togetherDaysAfter(
    ctx,
    coupleId,
    lastDate !== undefined && lastDate < coupleDay.local_date ? lastDate : coupleDay.local_date,
  );
  const resolvedDeadline = notBefore(
    await resolveNextActivityDeadlineAt(ctx, coupleId, qualifiedAt),
    restsAfter(days, qualifiedAt),
    0,
  );

  if (!existing) {
    await insertStreak(ctx, coupleId, {
      current_count: 1,
      longest_count: 1,
      last_qualified_date: coupleDay.local_date,
      last_qualified_couple_day_id: coupleDay.id,
      next_activity_deadline_at: resolvedDeadline,
      restorable_count: 0,
    });
    return eventId;
  }

  if (coupleDay.id === existing.last_qualified_couple_day_id) {
    await patchStreak(ctx, existing, { next_activity_deadline_at: resolvedDeadline });
    return eventId;
  }

  const previousObservedAt = await getCoupleDayStreakQualifiedAt(
    ctx,
    coupleId,
    existing.last_qualified_couple_day_id,
  );
  // Together days after the existing streak's last day move its deadline, unless its break is
  // stored, which stays final. They move a break's save and restore days either way.
  const brokeRests = previousObservedAt === null ? null : restsAfter(days, previousObservedAt);
  const previousRests = isStoredBreak(existing) ? null : brokeRests;
  const previousDeadline =
    previousObservedAt !== null
      ? notBefore(await resolveNextActivityDeadlineAt(ctx, coupleId, previousObservedAt), previousRests, 0)
      : (existing.next_activity_deadline_at ?? null);

  // A late-arriving historical day stays in the audit trail but cannot reorder the streak.
  if (previousObservedAt !== null && qualifiedAt <= previousObservedAt) {
    return eventId;
  }

  // After a move west, the rest of a date is a couple day of its own (`coupleDayAt`). The streak
  // counts dates, so that day takes over as the last one without adding to the count.
  if (coupleDay.local_date === existing.last_qualified_date) {
    await patchStreak(ctx, existing, {
      last_qualified_couple_day_id: coupleDay.id,
      next_activity_deadline_at: resolvedDeadline,
    });
    return eventId;
  }

  // A freeze the cron already spent on this gap, or one that is ready now, covers one missed day.
  const freezeOnGap = previousObservedAt !== null && freezeCoversGap(existing, previousObservedAt);
  let freezeUsedAt = existing.freeze_used_at;
  let continues = previousDeadline !== null && qualifiedAt < previousDeadline;
  if (continues && freezeOnGap) {
    // The day made it in time after all, for example from a phone that was offline. Give the freeze back.
    freezeUsedAt = undefined;
  } else if (
    !continues &&
    previousDeadline !== null &&
    existing.current_count >= MIN_PROTECTED_STREAK &&
    (freezeOnGap || freezeReadyBy(existing, previousDeadline))
  ) {
    continues = qualifiedAt < notBefore(await frozenDeadlineAt(ctx, coupleId, previousDeadline), previousRests, 1);
    if (continues) {
      freezeUsedAt = previousDeadline;
    }
  }

  let nextCurrentCount: number;
  let nextOffer: StreakOffer;
  let savedOn = existing.saved_on;
  if (continues) {
    nextCurrentCount = existing.current_count + 1;
    // A day that arrives late and fills the gap takes a stored break back. A new streak since
    // the break leaves the old streak's offer, also after it closed: a payment made in time can
    // still arrive, and then the old days count on top (`applyStreakRestore`).
    nextOffer = isStoredBreak(existing) ? NO_OFFER : offerOf(existing);
  } else {
    let offer = offerOf(existing);
    if (!isStoredBreak(existing) && existing.current_count >= MIN_PROTECTED_STREAK && previousDeadline !== null) {
      // The break is not stored yet. It came at the deadline, or a day later when a freeze covered the missed day.
      const breakDeadline = freezeOnGap
        ? notBefore(await frozenDeadlineAt(ctx, coupleId, previousDeadline), previousRests, 1)
        : previousDeadline;
      offer = await offerFor(ctx, coupleId, existing.current_count, existing.last_qualified_date, breakDeadline);
    }
    if (offer.restorable_through_date === existing.last_qualified_date) {
      offer = offerNow(offer, brokeRests, freezeOnGap);
    }
    // The offer of the streak that just broke stays for a late payment. One for a streak before that is
    // over once it closed, because the streak between them broke too.
    if (offer.restorable_through_date !== existing.last_qualified_date && !offerOpenAt(offer, qualifiedAt)) {
      offer = NO_OFFER;
    }
    const savesStreak =
      offer.restorable_through_date === existing.last_qualified_date &&
      offer.save_deadline !== undefined &&
      qualifiedAt < offer.save_deadline;
    if (savesStreak) {
      // Both partners showed up on the first day after the missed one, so the streak comes back
      // for free. The missed day does not count, and this day does.
      nextCurrentCount = offer.restorable_count + 1;
      nextOffer = NO_OFFER;
      savedOn = coupleDay.local_date;
    } else {
      nextCurrentCount = 1;
      nextOffer = offer;
    }
  }

  await patchStreak(ctx, existing, {
    current_count: nextCurrentCount,
    longest_count: Math.max(existing.longest_count, nextCurrentCount),
    last_qualified_date: coupleDay.local_date,
    last_qualified_couple_day_id: coupleDay.id,
    next_activity_deadline_at: resolvedDeadline,
    ...nextOffer,
    saved_on: savedOn,
    freeze_used_at: freezeUsedAt,
  });
  return eventId;
}

/**
 * The deadline `refreshLiveDeadline` would store and how it came about. `qualifiedAt` is when
 * both partners showed up on the last qualified day, null for a broken streak and for a day a paid
 * restore filled in. Those keep their stored deadline, and together days do not move it.
 */
type LiveDeadline = { deadline: string | null; frozen: boolean; qualifiedAt: string | null; rests: Rests | null };

/**
 * The deadline `refreshLiveDeadline` would store: the live deadline from the
 * last qualified day and the current partner zones, one day later when a freeze
 * covers the missed day, or the stored one when it cannot be recomputed. Reads only.
 * `frozen` is true when a freeze moved the deadline. Together days (`days`) move each
 * deadline to the end of the next day that does not rest the streak.
 */
async function liveStreakDeadline(
  ctx: ReaderCtx,
  coupleId: string,
  state: Doc<"streak_states"> | null,
  days: TogetherDays | null,
): Promise<LiveDeadline> {
  const stored = { deadline: state?.next_activity_deadline_at ?? null, frozen: false, qualifiedAt: null, rests: null };
  if (!state || state.current_count <= 0 || isStoredBreak(state)) {
    return stored;
  }
  const qualifiedAt = await getCoupleDayStreakQualifiedAt(ctx, coupleId, state.last_qualified_couple_day_id);
  if (qualifiedAt === null) {
    return stored;
  }
  const rests = restsAfter(days, qualifiedAt);
  const deadline = notBefore(await resolveNextActivityDeadlineAt(ctx, coupleId, qualifiedAt), rests, 0);
  if (freezeCoversGap(state, qualifiedAt)) {
    const frozenDeadline = notBefore(await frozenDeadlineAt(ctx, coupleId, deadline), rests, 1);
    return { deadline: frozenDeadline, frozen: true, qualifiedAt, rests };
  }
  return { deadline, frozen: false, qualifiedAt, rests };
}

/** Stores the live deadline when it moved. Returns the streak as stored now and its live deadline. */
async function refreshLiveDeadline(ctx: WriterCtx, coupleId: string) {
  const state = await getStreakState(ctx, coupleId);
  const days = await togetherDaysAfter(ctx, coupleId, state?.last_qualified_date);
  const live = await liveStreakDeadline(ctx, coupleId, state, days);
  if (state && live.deadline !== null && state.next_activity_deadline_at !== live.deadline) {
    await patchStreak(ctx, state, { next_activity_deadline_at: live.deadline });
    return { state: { ...state, next_activity_deadline_at: live.deadline }, live };
  }
  return { state, live };
}

/**
 * The streak day a reminder for `state` is about: its last qualified date and the freeze's stamp,
 * and the day the streak needs next when together days moved it off the usual one. `moved` is
 * true when together days put the deadline later than the stored one, which a location match
 * leaves as it was. The new one is stored then, and no reminder goes out for the old one.
 */
export async function streakReminderDay(
  ctx: WriterCtx,
  state: Doc<"streak_states">,
): Promise<{ moved: boolean; day: string | null }> {
  if (state.last_qualified_date === undefined) return { moved: false, day: null };
  const freeze = state.freeze_used_at === undefined ? "" : `:freeze:${state.freeze_used_at}`;
  const day = `${state.last_qualified_date}${freeze}`;
  const days = await togetherDaysAfter(ctx, state.couple_id, state.last_qualified_date);
  if (days === null) return { moved: false, day };
  const live = await liveStreakDeadline(ctx, state.couple_id, state, days);
  if (live.deadline !== null && live.deadline !== state.next_activity_deadline_at) {
    await patchStreak(ctx, state, { next_activity_deadline_at: live.deadline });
    return { moved: true, day };
  }
  const index = live.frozen ? 1 : 0;
  const needed = live.rests?.needed[index];
  const usual = live.rests === null ? undefined : addDaysToDate(live.rests.last, index + 1);
  return { moved: false, day: needed === usual ? day : `${day}:${needed}` };
}

type StreakBreakChange = Partial<
  Pick<Doc<"streak_states">, "current_count" | "freeze_used_at" | "next_activity_deadline_at"> & StreakOffer
>;

/**
 * What a passed deadline does to the streak, or null when nothing changes yet.
 * In order: a ready freeze covers one missed day, a streak shorter than
 * MIN_PROTECTED_STREAK restarts at zero, and a longer one opens its offer: a free
 * save on the next couple day, then a paid restore on the two days after it.
 * A new streak that breaks while an older streak's offer is open is always short,
 * so it restarts at zero and leaves that offer alone.
 */
async function streakBreakChange(
  ctx: ReaderCtx,
  coupleId: string,
  state: Doc<"streak_states"> | null,
  deadline: string | null,
  now: string,
  rests: Rests | null,
): Promise<StreakBreakChange | null> {
  if (!state || state.current_count <= 0 || isStoredBreak(state) || deadline === null || now < deadline) {
    return null;
  }
  if (state.current_count < MIN_PROTECTED_STREAK) {
    return { current_count: 0 };
  }
  if (freezeReadyBy(state, deadline)) {
    // A freeze covers one day only. When the day after is also gone, the streak breaks.
    const frozenDeadline = notBefore(await frozenDeadlineAt(ctx, coupleId, deadline), rests, 1);
    if (now < frozenDeadline) {
      return { freeze_used_at: deadline, next_activity_deadline_at: frozenDeadline };
    }
  }
  return await offerFor(ctx, coupleId, state.current_count, state.last_qualified_date, deadline);
}

/**
 * Stores what a passed deadline does:
 * uses a free freeze, restarts a short streak, or opens the save and restore offer.
 */
export async function detectStreakBreak(ctx: WriterCtx, coupleId: string): Promise<void> {
  const { state, live } = await refreshLiveDeadline(ctx, coupleId);
  const change = await streakBreakChange(ctx, coupleId, state, live.deadline, nowIso(), live.rests);
  if (state && change) {
    await patchStreak(ctx, state, change);
    // A freeze keeps the count. A break shows 0 on both Lock Screens, and no one acted to cause it.
    if (change.current_count === 0 || change.restorable_count !== undefined) {
      for (const member of await listActiveMembers(ctx, coupleId)) {
        await enqueueLockScreenRefreshForUser(ctx, { couple_id: coupleId, user_id: member.user_id, delay_seconds: 0 });
      }
    }
    if (change.restorable_count !== undefined) await enqueueStreakSavePushes(ctx, { ...state, ...change });
  }
}

/** Local hour of the streak save push: late enough to wake nobody, early enough for both to have the day. */
const STREAK_SAVE_HOUR = 12;
/** A break found late still gets its push when this much of the free save day is left. */
const STREAK_SAVE_MIN_LEAD_HOURS = 2;

/**
 * Tells both partners, once per broken streak, that the streak comes back if both show up on the
 * free save day. It goes out at noon on each partner's clock, or at once when no noon is left, and is
 * dropped then if the streak is back or the person already showed up (`streakSavePushStillWanted`).
 */
async function enqueueStreakSavePushes(ctx: WriterCtx, state: Doc<"streak_states">): Promise<void> {
  const offer = await currentOffer(ctx, state, await togetherDaysAfter(ctx, state.couple_id, state.last_qualified_date));
  const deadline = offer.save_deadline;
  const now = nowIso();
  if (deadline === undefined || !(await coupleHasEntitledMember(ctx, state.couple_id))) return;
  for (const member of await listActiveMembers(ctx, state.couple_id)) {
    const timeZone = await resolveMemberStreakTimeZone(ctx, member.user_id);
    const latest = addHours(deadline, -STREAK_SAVE_MIN_LEAD_HOURS);
    const today = localDateOf(now, timeZone);
    const noon = [today, addDaysToDate(today, 1)]
      .map((date) => new Date(zonedLocalToUtcMs(date, timeZone, STREAK_SAVE_HOUR)).toISOString())
      .find((at) => at > now && at <= latest);
    const at = noon ?? now;
    if (at > latest) continue;
    await enqueueNotificationForUser(ctx, {
      recipient_user_id: member.user_id,
      kind: "streak_save",
      payload: {
        type: "streak_save",
        couple_id: state.couple_id,
        current_count: offer.restorable_count,
        expires_at: deadline,
        route: "streak",
        deeplink: "paeonia://streak",
      },
      dedupe_key: `streak_save:${state.couple_id}:${state.last_qualified_date}:${member.user_id}`,
      apns_push_type: "alert",
      apns_collapse_id: `streak:${state.couple_id}`,
      scheduled_for: at,
    });
  }
}

/** Whether a due streak save push still tells `userId` something: the save is open and waits for them. */
export async function streakSavePushStillWanted(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
  now: string,
): Promise<boolean> {
  if (!(await coupleHasEntitledMember(ctx, coupleId))) return false;
  if (!(await readCoupleStreak(ctx, coupleId, now)).save_available) return false;
  return !(await getCoupleStreakParticipationForUser(ctx, coupleId, userId, now)).current_user_contributed_today;
}

export type CoupleStreak = {
  current_count: number;
  longest_count: number;
  last_qualified_date: string | null;
  /** The broken streak comes back for free if both partners show up before `save_deadline`. */
  save_available: boolean;
  /** The broken streak can be bought back now, before `restore_deadline`. */
  restore_available: boolean;
  /** The count of the broken streak while it can still come back, otherwise 0. */
  restorable_count: number;
  /** The end of the free save day while the broken streak can still come back, otherwise null. */
  save_deadline: string | null;
  /** The end of the paid restore days while the broken streak can still come back, otherwise null. */
  restore_deadline: string | null;
  /**
   * The couple's local date on which both partners last won a broken streak back for free, or null.
   * While it equals `last_qualified_date`, the save is the streak's newest day.
   */
  saved_on: string | null;
  /** A free freeze would cover a missed day of this streak. */
  freeze_available: boolean;
  /** When the next free freeze is ready, or null when one is ready now. */
  freeze_ready_at: string | null;
  /** The couple missed a day and a freeze is keeping the streak alive until the next deadline. */
  freeze_saved_streak: boolean;
  /** When a live streak breaks unless both partners show up first, or null when there is no live streak. */
  next_activity_deadline_at: string | null;
  /**
   * When a live streak starts and stops resting on together days before retirement
   * (`lib/together.ts`): the resting days that hold now, or else the next ones. Null for both
   * without them, and always from then on. Builds from before then read it, and newer ones ignore it.
   */
  rest_starts_at: string | null;
  rest_ends_at: string | null;
};

/**
 * Like `getCoupleStreakForCouple`, without the writes. Reports
 * the state `detectStreakBreak` would store right now: a zone-moved deadline, a
 * freeze that covers a missed day, and a streak that just broke as count 0 with
 * its save or restore offer open. Safe in a query. The streak cron persists the same state, so a subscribed query flips
 * when the stored row changes. Between the deadline and the next cron run the
 * clock alone changes the answer, which a cached query does not see. A caller that passes its own
 * `now` (the Lock Screen read) gets the streak as of that time.
 */
export async function readCoupleStreak(
  ctx: ReaderCtx,
  coupleId: string | null | undefined,
  now: string = nowIso(),
): Promise<CoupleStreak> {
  if (!coupleId) {
    return fail("42501", "active entitled couple access is required");
  }
  const stored = await getStreakState(ctx, coupleId);
  const days = await togetherDaysAfter(ctx, coupleId, stored?.last_qualified_date);
  const live = await liveStreakDeadline(ctx, coupleId, stored, days);
  const change = await streakBreakChange(ctx, coupleId, stored, live.deadline, now, live.rests);
  const state = stored && change ? { ...stored, ...change } : stored;
  const deadline = change?.next_activity_deadline_at ?? live.deadline;
  const broken = deadline !== null && now >= deadline;
  const currentCount = broken ? 0 : (state?.current_count ?? 0);
  // A break found just now is the live streak's, so its days are known already.
  const offer = !state
    ? NO_OFFER
    : change?.restorable_count !== undefined
      ? offerNow(offerOf(state), live.rests, live.frozen)
      : await currentOffer(ctx, state, days);
  const offerOpen = state !== null && offerOpenAt(offer, now);
  const saveOpen = offerOpen && offer.save_deadline !== undefined && now < offer.save_deadline;
  const readyAt = state ? freezeReadyAt(state) : null;
  const rest = currentCount > 0 && deadline !== null ? restInstants(days, live, deadline, now) : null;
  return {
    current_count: currentCount,
    longest_count: state?.longest_count ?? 0,
    last_qualified_date: state?.last_qualified_date ?? null,
    save_available: saveOpen,
    restore_available: purchaseOpenAt(offer, now),
    restorable_count: offerOpen ? offer.restorable_count : 0,
    save_deadline: offerOpen ? (offer.save_deadline ?? null) : null,
    restore_deadline: offerOpen ? (offer.restore_deadline ?? null) : null,
    saved_on: state?.saved_on ?? null,
    freeze_available: currentCount >= MIN_PROTECTED_STREAK && (readyAt === null || readyAt <= now),
    freeze_ready_at: readyAt !== null && readyAt > now ? readyAt : null,
    freeze_saved_streak: currentCount > 0 && (live.frozen || change?.freeze_used_at !== undefined),
    next_activity_deadline_at: currentCount > 0 ? deadline : null,
    rest_starts_at: rest?.startsAt ?? null,
    rest_ends_at: rest?.endsAt ?? null,
  };
}

/**
 * When the live streak rests around `now` (`restSpan`), on the streak's clock. A rest that comes
 * after the day the streak needs next starts when that day's `deadline` passes, and not before.
 * A day a paid restore filled in rests nothing until both partners show up again.
 */
function restInstants(
  days: TogetherDays | null,
  live: LiveDeadline,
  deadline: string,
  now: string,
): { startsAt: string; endsAt: string } | null {
  if (days === null || live.qualifiedAt === null) return null;
  const last = dayOf(days.clock, live.qualifiedAt);
  const span = restSpan(days, last, dayOf(days.clock, now));
  if (span === null) return null;
  const neededNext = live.rests?.needed[live.frozen ? 1 : 0] ?? addDaysToDate(last, live.frozen ? 2 : 1);
  const startsAt = dayEnd(days.clock, addDaysToDate(span.from, -1));
  return {
    startsAt: span.from > neededNext && deadline > startsAt ? deadline : startsAt,
    endsAt: dayEnd(days.clock, span.until),
  };
}

/** Persists a break and its offer first, then reads. */
export async function getCoupleStreakForCouple(
  ctx: WriterCtx,
  coupleId: string | null | undefined,
): Promise<CoupleStreak> {
  if (!coupleId) {
    return fail("42501", "active entitled couple access is required");
  }
  await detectStreakBreak(ctx, coupleId);
  return await readCoupleStreak(ctx, coupleId);
}

export type StreakParticipation = { current_user_contributed_today: boolean; partner_contributed_today: boolean };

/** Who has contributed on one couple day. Reads only data of that day, so it does not depend on the clock. */
export async function getCoupleStreakParticipationForDay(
  ctx: ReaderCtx,
  coupleId: string,
  currentUserId: string,
  coupleDayId: string,
): Promise<StreakParticipation> {
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
    .collect();
  let partnerContributed = false;
  for (const member of members) {
    if (member.user_id === currentUserId) continue;
    if (await firstActivityOfDay(ctx, coupleDayId, member.user_id)) partnerContributed = true;
  }
  return {
    current_user_contributed_today: (await firstActivityOfDay(ctx, coupleDayId, currentUserId)) !== null,
    partner_contributed_today: partnerContributed,
  };
}

export async function getCoupleStreakParticipationForUser(
  ctx: ReaderCtx,
  coupleId: string,
  currentUserId: string,
  observedAt: string = nowIso(),
): Promise<StreakParticipation> {
  const day = await findCoupleDayAt(ctx, coupleId, observedAt);
  if (!day) {
    return { current_user_contributed_today: false, partner_contributed_today: false };
  }
  return await getCoupleStreakParticipationForDay(ctx, coupleId, currentUserId, day.id);
}

async function activeCoupleIdsForUser(ctx: ReaderCtx, userId: string): Promise<string[]> {
  const memberships = await ctx.db
    .query("couple_members")
    .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", userId).eq("status", "active"))
    .collect();
  const ids: string[] = [];
  for (const membership of memberships) {
    const couple = await getByUuid(ctx, "couples", membership.couple_id);
    if (couple?.status === "active") {
      ids.push(couple.id);
    }
  }
  return ids;
}

type DeviceSnapshot = {
  time_zone_id?: string | null;
  last_seen_at: string;
  disabled_at?: string | null;
};

/**
 * Call after inserting or updating a user_devices row. Pass the row as it was before the
 * update (omit on insert) so unchanged updates are skipped.
 */
export async function refreshStreakAfterDeviceTimeZoneChange(
  ctx: WriterCtx,
  userId: string,
  after: DeviceSnapshot,
  before?: DeviceSnapshot | null,
): Promise<void> {
  if (
    before &&
    (before.time_zone_id ?? null) === (after.time_zone_id ?? null) &&
    before.last_seen_at === after.last_seen_at &&
    (before.disabled_at ?? null) === (after.disabled_at ?? null)
  ) {
    return;
  }
  await refreshAfterTimeZoneChange(ctx, userId);
}

/**
 * Call after updating `profiles.time_zone_id` on an existing row.
 */
export async function refreshStreakAfterProfileTimeZoneChange(
  ctx: WriterCtx,
  userId: string,
  beforeTimeZoneId: string | null | undefined,
  afterTimeZoneId: string | null | undefined,
): Promise<void> {
  if ((beforeTimeZoneId ?? null) === (afterTimeZoneId ?? null)) {
    return;
  }
  await refreshAfterTimeZoneChange(ctx, userId);
}

/**
 * The member's zone (`resolveMemberStreakTimeZone`) may have moved. It sets their streak
 * deadlines, their evening streak reminders and their daily reminders.
 */
async function refreshAfterTimeZoneChange(ctx: WriterCtx, userId: string): Promise<void> {
  for (const coupleId of await activeCoupleIdsForUser(ctx, userId)) {
    await detectStreakBreak(ctx, coupleId);
    await scheduleEveningReminder(ctx, coupleId);
  }
  await scheduleDailyReminders(ctx, userId, nowIso());
}

/**
 * Why a payment for a streak restore can never be used, as the message of its failure. The app closes
 * such a payment and tells the buyer once, so every other failure has to say something else.
 */
export const UNUSABLE_STREAK_PAYMENT = {
  /** Paid in time, but the couple has lost another streak since. */
  gone: "This payment's streak can no longer be restored",
  late: "This payment came after the time to restore the streak",
  alreadyBack: "This payment's streak was already restored",
  otherCouple: "This payment was for another relationship",
  refunded: "Apple refunded this streak restore",
} as const;

export type StreakRestoreResult =
  | { ok: true; restoredCount: number; replayed: boolean }
  | { ok: false; error: string; status: number };

export function unusableStreakPayment(reason: keyof typeof UNUSABLE_STREAK_PAYMENT) {
  return { ok: false as const, error: UNUSABLE_STREAK_PAYMENT[reason], status: 409 };
}

/** What a payment already did, or null when it has restored nothing yet. */
export async function usedStreakPayment(
  ctx: ReaderCtx,
  environment: "xcode" | "sandbox" | "production",
  transactionId: string,
): Promise<StreakRestoreResult | null> {
  const used = await ctx.db
    .query("streak_restorations")
    .withIndex("by_environment_transaction_id", (q) =>
      q.eq("environment", environment).eq("transaction_id", transactionId),
    )
    .unique();
  return used && { ok: true, restoredCount: used.restored_count, replayed: true };
}

/** The answer to a payment that may count later. Every app keeps it, because the message is no reason to close it. */
const STREAK_NOT_OPEN_YET = { ok: false as const, error: "No streak is available to restore", status: 409 };

/**
 * Whether a payment made at `paidAt` was for the streak whose offer `state` holds. It was if that streak
 * could be bought back then, by the deadlines of the break or by where together days moved them since
 * (`offer`). A phone whose clock is ahead sells the restore on the free save day, so that day counts too.
 * No older streak could still be bought back then, because this one ran for days after that offer closed.
 * A newer streak that started and broke after the payment took the old one with it.
 */
function paymentCovers(state: Doc<"streak_states">, offer: StreakOffer, paidAt: string): boolean {
  if (state.save_deadline === undefined || !offerOpenAt(offer, paidAt)) return false;
  if (paidAt < addHours(state.save_deadline, -24)) return false;
  const newStreakBroke = !isStoredBreak(state) && state.current_count === 0;
  return !newStreakBroke || (state.next_activity_deadline_at ?? "") <= paidAt;
}

/** Why a payment made at `paidAt` restores nothing, when no open offer in `state` was bought with it. */
async function whyPaymentIsUnusable(
  ctx: ReaderCtx,
  state: Doc<"streak_states"> | null,
  coupleId: string,
  offer: StreakOffer,
  paidAt: string,
): Promise<keyof typeof UNUSABLE_STREAK_PAYMENT> {
  const paidOn = paidAt.slice(0, 10);
  // Both partners paid for the same streak. The next one to break can be bought two days after a restore
  // at the earliest, so a payment within a day of it was for the streak that came back.
  for (const member of await listActiveMembers(ctx, coupleId)) {
    const restored = await ctx.db
      .query("streak_restorations")
      .withIndex("by_purchaser_user_id_restored_at", (q) =>
        q.eq("purchaser_user_id", member.user_id).gt("restored_at", addHours(paidAt, -24)),
      )
      .collect();
    if (restored.some((one) => one.couple_id === coupleId && (one.restorable_through_date ?? "") < paidOn)) {
      return "alreadyBack";
    }
  }
  if (offer.restore_deadline !== undefined && paidAt >= offer.restore_deadline) return "late";
  // A day that arrived late, or the free save, brought the streak back. It then runs from before the
  // missed day, which is at least two days before the first day it could be bought.
  const isRunning = state !== null && state.restorable_count === 0 && state.current_count > 0;
  if (isRunning && state.last_qualified_date !== undefined) {
    const startedBy = addDaysToDate(state.last_qualified_date, 1 - state.current_count);
    if (startedBy <= addDaysToDate(paidOn, -3)) return "alreadyBack";
  }
  return "gone";
}

/** For an app that can't close a payment: refuses one while no streak can be bought back, whenever it was made. */
async function noStreakForSaleNow(ctx: WriterCtx, coupleId: string) {
  await detectStreakBreak(ctx, coupleId);
  const state = await getStreakState(ctx, coupleId);
  const days = state ? await togetherDaysAfter(ctx, coupleId, state.last_qualified_date) : null;
  const offer = state ? await currentOffer(ctx, state, days) : NO_OFFER;
  return state && purchaseOpenAt(offer, nowIso()) ? null : STREAK_NOT_OPEN_YET;
}

/** What keeps a payment made at `paidAt` from restoring the couple's streak now, or null when nothing does. */
export async function streakPaymentRefusal(ctx: WriterCtx, coupleId: string, paidAt: string) {
  // The offer may not be stored yet if the deadline passed since the last cron run.
  await detectStreakBreak(ctx, coupleId);
  const state = await getStreakState(ctx, coupleId);
  const days = state ? await togetherDaysAfter(ctx, coupleId, state.last_qualified_date) : null;
  const offer = state ? await currentOffer(ctx, state, days) : NO_OFFER;
  if (!state || !paymentCovers(state, offer, paidAt)) {
    return unusableStreakPayment(await whyPaymentIsUnusable(ctx, state, coupleId, offer, paidAt));
  }
  // The first day after the missed one is the free save, and the two may still take it.
  return nowIso() < state.save_deadline! ? STREAK_NOT_OPEN_YET : null;
}

/**
 * Brings back the streak a payment was for, and never another one. Apple's purchase time decides, not when
 * the payment arrives: it counts if the streak could be bought back then, as long as no other streak has
 * broken since. Every other payment fails with a reason in `UNUSABLE_STREAK_PAYMENT`.
 */
export async function applyStreakRestore(
  ctx: WriterCtx,
  args: {
    couple_id: string;
    purchaser_user_id: string;
    product_id: string;
    environment: "xcode" | "sandbox" | "production";
    transaction_id: string;
    original_transaction_id?: string | null;
    /** Apple's purchase time. Without one the payment counts as made now. */
    purchased_at?: string | null;
    /** Apple took the money back. Such a purchase restores nothing, unless it already did. */
    revoked?: boolean;
    /** The app can close a payment, so this one only counts for the streak it was made for. */
    goes_by_purchase_time?: boolean;
    raw_payload_id?: string | null;
  },
): Promise<StreakRestoreResult> {
  const used = await usedStreakPayment(ctx, args.environment, args.transaction_id);
  if (used) return used;
  if (args.revoked) return unusableStreakPayment("refunded");

  const now = nowIso();
  const refusal = args.goes_by_purchase_time
    ? await streakPaymentRefusal(ctx, args.couple_id, args.purchased_at ?? now)
    : await noStreakForSaleNow(ctx, args.couple_id);
  if (refusal) return refusal;
  const state = (await getStreakState(ctx, args.couple_id))!;

  let resolvedCount: number;
  let resolvedDay: Pick<
    Doc<"streak_states">,
    "last_qualified_date" | "last_qualified_couple_day_id" | "next_activity_deadline_at"
  >;
  if (!isStoredBreak(state) && state.current_count > 0) {
    // Both partners started a new streak after the break, and it is still going (detectStreakBreak
    // above zeroes one that broke). Its days count on top of the old streak, and its deadline stays.
    resolvedCount = state.restorable_count + state.current_count;
    resolvedDay = {
      last_qualified_date: state.last_qualified_date,
      last_qualified_couple_day_id: state.last_qualified_couple_day_id,
      next_activity_deadline_at: state.next_activity_deadline_at,
    };
  } else {
    resolvedCount = state.restorable_count;
    // The streak goes on from yesterday, so the couple keeps all of today. Yesterday by the
    // calendar, in the zone that anchors today. Noon stays inside the day even across a daylight
    // saving change, where now minus 24 hours can land on today or two days back.
    const todayId = await getOrCreateCoupleDayAt(ctx, args.couple_id, now);
    const today = (await getByUuid(ctx, "couple_days", todayId))!;
    const yesterdayNoon = zonedLocalToUtcMs(addDaysToDate(today.local_date, -1), today.anchor_time_zone_id, 12);
    const yesterdayId = await getOrCreateCoupleDayAt(ctx, args.couple_id, new Date(yesterdayNoon).toISOString());
    const yesterday = (await getByUuid(ctx, "couple_days", yesterdayId))!;
    resolvedDay = {
      last_qualified_date: yesterday.local_date,
      last_qualified_couple_day_id: yesterdayId,
      next_activity_deadline_at: await resolveNextActivityDeadlineAt(ctx, args.couple_id, yesterday.starts_at),
    };
  }

  await patchStreak(ctx, state, {
    current_count: resolvedCount,
    longest_count: Math.max(state.longest_count, resolvedCount),
    ...resolvedDay,
    ...NO_OFFER,
    restored_at: now,
    last_restore_transaction_id: args.transaction_id,
  });
  await ctx.db.insert("streak_restorations", {
    id: newUuid(),
    couple_id: args.couple_id,
    purchaser_user_id: args.purchaser_user_id,
    product_id: args.product_id,
    environment: args.environment,
    transaction_id: args.transaction_id,
    original_transaction_id: args.original_transaction_id ?? undefined,
    restored_count: resolvedCount,
    restorable_through_date: state.restorable_through_date,
    purchased_at: args.purchased_at ?? undefined,
    restored_at: now,
    raw_payload_id: args.raw_payload_id ?? undefined,
    status: "applied",
    created_at: now,
  });
  return { ok: true, restoredCount: resolvedCount, replayed: false };
}
