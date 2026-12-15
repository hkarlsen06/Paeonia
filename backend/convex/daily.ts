import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, type MutationCtx } from "./_generated/server";
import { mutation } from "./lib/functions";
import { canAccessCoupleContent, getCurrentEntitledCoupleId } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { runClientOperation } from "./lib/clientOperations";
import { findCoupleDayAt, getOrCreateCoupleDayAt, resolveCoupleDayAnchor } from "./lib/coupleDays";
import { getByUuid, type ReaderCtx } from "./lib/db";
import {
  getDailyAnswerDetailsForContext,
  getDailyAnswerHistoryDetails,
  resetDailyChallengeForCouple,
  submitDailyAnswer,
  type ClientOperationArgs,
} from "./lib/dailyAnswers";
import {
  activeInstanceOfDay,
  type DailyQuestionRow,
  ensureDailyQuestion,
  isTopicInstance,
  getDailyQuestionsHistory,
  readDailyQuestionsForFrame,
  insertDailyQuestionInstance,
  pickDailyQuestionVersion,
  visibleAnswersOf,
} from "./lib/dailyQuestions";
import { addRoundInfo } from "./lib/dailyQuestionRounds";
import { fail } from "./lib/errors";
import { findFirstDayDraft, hasPendingFirstDayAnswer } from "./lib/firstDay";
import { newUuid, optionalTimestampArg, timestampArg, uuidArg } from "./lib/ids";
import {
  getCoupleStreakForCouple,
  getCoupleStreakParticipationForDay,
  readCoupleStreak,
  type CoupleStreak,
} from "./lib/streaks";
import { dailyDraftRoom, onlineUserIds, setPresent } from "./lib/presence";
import { addDaysToInstant, localDateOf, nowIso } from "./lib/time";

/**
 * Daily questions and answers. Writes are mutations. Reads are queries, so the iOS
 * client can both call them once and subscribe to them. Return values keep the
 * shape PostgREST returned for the Supabase RPCs.
 */

const nullableString = v.optional(v.union(v.null(), v.string()));

const clientOperationArgs = {
  p_client_operation_id: v.string(),
  p_client_id: v.string(),
  p_client_sequence: v.number(),
  p_local_created_at: nullableString,
};

const DAILY_SHUFFLE_LIMIT = 30;
const SHUFFLE_EXCLUDE_DAYS = 14;

/**
 * A draft report ends this long after the last one. A couple day is over by then, and the phone
 * reports again whenever it loads the question, so this only matters when the phone went quiet.
 */
const DAILY_DRAFT_TIMEOUT_MS = 26 * 60 * 60 * 1000;

type OperationArgs = {
  p_client_operation_id: string;
  p_client_id: string;
  p_client_sequence: number;
  p_local_created_at?: string | null;
};

function operationFrom(args: OperationArgs): ClientOperationArgs {
  if (args.p_local_created_at === null || args.p_local_created_at === undefined) {
    return fail("23514", "daily operation timestamp is required");
  }
  return {
    clientOperationId: uuidArg(args.p_client_operation_id),
    clientId: uuidArg(args.p_client_id),
    clientSequence: args.p_client_sequence,
    localCreatedAt: timestampArg(args.p_local_created_at),
  };
}

// ---- today's challenge ----

async function startChallenge(ctx: MutationCtx, userId: string, args: OperationArgs): Promise<string> {
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const operation = operationFrom(args);
  const stored = await runClientOperation(
    ctx,
    userId,
    {
      client_operation_id: operation.clientOperationId,
      client_id: operation.clientId,
      client_sequence: operation.clientSequence,
      local_created_at: operation.localCreatedAt,
      operation_kind: "start_daily_challenge",
      idempotency_scope: "daily_challenges",
      request: { kind: "start_daily_challenge", couple_id: coupleId, local_created_at: operation.localCreatedAt },
    },
    async () => {
      const coupleDayId = await getOrCreateCoupleDayAt(ctx, coupleId, operation.localCreatedAt);
      await ensureDailyQuestion(ctx, coupleDayId);
      return { couple_day_id: coupleDayId };
    },
  );
  return stored.couple_day_id;
}

/** Swaps the day's question for another one. Either partner can, until someone has answered it. */
async function shuffleQuestion(ctx: MutationCtx, userId: string, args: OperationArgs): Promise<string> {
  const operation = operationFrom(args);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const stored = await runClientOperation(
    ctx,
    userId,
    {
      client_operation_id: operation.clientOperationId,
      client_id: operation.clientId,
      client_sequence: operation.clientSequence,
      local_created_at: operation.localCreatedAt,
      operation_kind: "shuffle_daily_question",
      idempotency_scope: "daily_challenges",
      request: {
        kind: "shuffle_daily_question",
        couple_id: coupleId,
        user_id: userId,
        local_created_at: operation.localCreatedAt,
      },
    },
    async () => {
      const coupleDayId = await getOrCreateCoupleDayAt(ctx, coupleId, operation.localCreatedAt);
      await ensureDailyQuestion(ctx, coupleDayId);

      const shuffles = await ctx.db
        .query("daily_question_shuffles")
        .withIndex("by_couple_day_id_user_id", (q) => q.eq("couple_day_id", coupleDayId).eq("user_id", userId))
        .collect();
      if (shuffles.length >= DAILY_SHUFFLE_LIMIT) {
        fail("23514", "daily shuffle limit reached");
      }

      const active = (await activeInstanceOfDay(ctx, coupleDayId))!;
      // An answer, even the partner's, makes the question theirs to share, so it stays.
      if ((await visibleAnswersOf(ctx, active.id)).length > 0 || await hasPendingFirstDayAnswer(ctx, coupleId, active.id)) {
        fail("23514", "answered daily questions cannot be shuffled");
      }
      const draftRoom = dailyDraftRoom(coupleId, active.id);
      if ((await onlineUserIds(ctx, draftRoom)).some((id) => id !== userId)) {
        fail("23514", "partner is answering this daily question");
      }
      // Nobody can join the room of a skipped question, so the caller's own entry would only wait out its timeout.
      await setPresent(ctx, draftRoom, userId, false, DAILY_DRAFT_TIMEOUT_MS);

      const skippedQuestionId = active.question_id;
      const pickedVersionId = await pickDailyQuestionVersion(ctx, coupleId, coupleDayId, skippedQuestionId);

      const now = nowIso();
      await ctx.db.patch(active._id, { status: "shuffled", replaced_at: now });
      const replacementId = await insertDailyQuestionInstance(ctx, {
        couple_day_id: coupleDayId,
        question_version_id: pickedVersionId,
      });
      await ctx.db.patch(active._id, { replaced_by_instance_id: replacementId });
      await ctx.db.insert("daily_question_shuffles", {
        id: newUuid(),
        couple_id: coupleId,
        couple_day_id: coupleDayId,
        user_id: userId,
        question_id: skippedQuestionId,
        skipped_instance_id: active.id,
        replacement_instance_id: replacementId,
        skipped_at: now,
        exclude_until: addDaysToInstant(now, SHUFFLE_EXCLUDE_DAYS),
      });
      return { replacement_instance_id: replacementId, couple_day_id: coupleDayId };
    },
  );
  return stored.couple_day_id;
}

/** Fills in, for each of today's questions, whether the partner has unsent work on it and which question they skipped to get it. */
async function addPartnerDraftAndSkip(ctx: ReaderCtx, userId: string, coupleId: string, rows: DailyQuestionRow[]) {
  const currentRows = rows.filter((row) => row.is_current_day);
  await Promise.all(
    currentRows.map(async (row) => {
      const [online, shuffle] = await Promise.all([
        onlineUserIds(ctx, dailyDraftRoom(coupleId, row.instance_id)),
        ctx.db
          .query("daily_question_shuffles")
          .withIndex("by_replacement_instance_id", (q) => q.eq("replacement_instance_id", row.instance_id))
          .first(),
      ]);
      row.partner_has_draft = online.some((id) => id !== userId);
      row.partner_skipped_instance_id = shuffle && shuffle.user_id !== userId ? shuffle.skipped_instance_id : null;
    }),
  );
}

function byString(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/**
 * The snapshot row. `couple_day_id`, `local_date`, `starts_at`, and `ends_at` describe the couple day
 * the snapshot is for (null when today has no couple day yet), so the client knows when to start a new day.
 */
async function snapshotRow(
  ctx: ReaderCtx,
  userId: string,
  coupleId: string,
  source: { kind: "today" } | { kind: "day"; day: Doc<"couple_days"> },
  streak: CoupleStreak,
) {
  const now = nowIso();
  const [day, resolvedAnchor] =
    source.kind === "day"
      ? [source.day, null]
      : await Promise.all([findCoupleDayAt(ctx, coupleId, now), resolveCoupleDayAnchor(ctx, coupleId)]);
  const anchorTimeZoneId = day?.anchor_time_zone_id ?? resolvedAnchor!.anchor_time_zone_id;
  const questionTimeZoneId = source.kind === "day" ? anchorTimeZoneId : resolvedAnchor!.anchor_time_zone_id;
  const { questions, loaded } = await readDailyQuestionsForFrame(ctx, userId, coupleId, {
    now: source.kind === "day" ? source.day.starts_at : now,
    anchorTimeZoneId: questionTimeZoneId,
    todayLocalDate: source.kind === "day" ? source.day.local_date : localDateOf(now, questionTimeZoneId),
    currentDay: day,
  });
  const [, , answerDetails, participation] = await Promise.all([
    addRoundInfo(ctx, userId, coupleId, questions, loaded),
    addPartnerDraftAndSkip(ctx, userId, coupleId, questions),
    getDailyAnswerDetailsForContext(
      ctx,
      questions.map((row) => row.couple_day_id),
      userId,
      coupleId,
      loaded,
    ),
    day
      ? getCoupleStreakParticipationForDay(ctx, coupleId, userId, day.id)
      : Promise.resolve({ current_user_contributed_today: false, partner_contributed_today: false }),
  ]);
  questions.sort((a, b) => {
    if (a.is_current_day !== b.is_current_day) return a.is_current_day ? -1 : 1;
    return byString(b.starts_at, a.starts_at) || byString(a.instance_id, b.instance_id);
  });
  answerDetails.sort(
    (a, b) =>
      byString(a.couple_day_id, b.couple_day_id) ||
      byString(a.answered_at, b.answered_at) ||
      byString(a.answer_id, b.answer_id),
  );
  // A day snapshot must not change with the clock, so its generated_at is the newest
  // data timestamp. The iOS decoder needs the field, so it cannot be dropped.
  const generatedAt =
    source.kind === "day"
      ? [source.day.starts_at, ...answerDetails.map((row) => row.answered_at)].reduce((a, b) => (a > b ? a : b))
      : now;
  return [
    {
      questions,
      answer_details: answerDetails,
      streak: { ...streak, ...participation },
      generated_at: generatedAt,
      anchor_time_zone_id: anchorTimeZoneId,
      couple_day_id: day?.id ?? null,
      local_date: day?.local_date ?? null,
      starts_at: day?.starts_at ?? null,
      ends_at: day?.ends_at ?? null,
    },
  ];
}

/**
 * Port of `internal.get_today_daily_challenge_snapshot` for the mutations: the snapshot of the couple day
 * the operation targeted, or today when it is unknown. Also stores a restore offer if the streak just broke.
 */
async function snapshotAfterOperation(ctx: MutationCtx, userId: string, coupleDayId: string | null) {
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const streak = await getCoupleStreakForCouple(ctx, coupleId);
  const day = coupleDayId === null ? null : await getByUuid(ctx, "couple_days", coupleDayId);
  const source = day && day.couple_id === coupleId ? ({ kind: "day", day } as const) : ({ kind: "today" } as const);
  return await snapshotRow(ctx, userId, coupleId, source, streak);
}

export const start_daily_challenge_snapshot = readerMutation("daily:start_daily_challenge_snapshot", {
  args: clientOperationArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleDayId = await startChallenge(ctx, userId, args);
    return await snapshotAfterOperation(ctx, userId, coupleDayId);
  },
});

/**
 * Today's snapshot by the server clock. A query, so it is right for one-shot reads. Convex reruns a query only
 * when data it read changes, so a result that depends on the clock can come back stale after midnight, even to a
 * new subscription with the same arguments. `p_day_key` is ignored. The client supplies a fresh key whenever discovery starts
 * so an earlier cached result cannot keep it on an expired day. Subscribers that know their
 * couple day should use `get_daily_challenge_snapshot` instead.
 */
export const get_today_daily_challenge_snapshot = readerQuery("daily:get_today_daily_challenge_snapshot", {
  args: { p_day_key: v.optional(v.string()) },
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    return await snapshotRow(ctx, userId, coupleId, { kind: "today" }, await readCoupleStreak(ctx, coupleId));
  },
});

/**
 * The snapshot for one couple day, built only from stored data (apart from the streak counts, which read the
 * clock). Every write that changes it touches a row it reads, so a subscription stays current until `ends_at`.
 * After that the client calls `start_daily_challenge_snapshot` and subscribes to the new `couple_day_id`.
 */
export const get_daily_challenge_snapshot = readerQuery("daily:get_daily_challenge_snapshot", {
  args: { p_couple_day_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const day = await getByUuid(ctx, "couple_days", uuidArg(args.p_couple_day_id));
    // An unknown day and a day of another couple fail the same way, so ids do not leak.
    if (!day || !(await canAccessCoupleContent(ctx, userId, day.couple_id))) {
      return fail("42501", "active entitled couple access is required");
    }
    return await snapshotRow(ctx, userId, day.couple_id, { kind: "day", day }, await readCoupleStreak(ctx, day.couple_id));
  },
});

export const shuffle_daily_question_snapshot = readerMutation("daily:shuffle_daily_question_snapshot", {
  args: clientOperationArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleDayId = await shuffleQuestion(ctx, userId, args);
    return await snapshotAfterOperation(ctx, userId, coupleDayId);
  },
});

/**
 * Says whether the caller has unsent work on a daily question on their phone: something typed,
 * picked or staged, a recording in progress, or an answer not yet sent. While one partner has
 * some, the other cannot skip the question. `false` clears it.
 */
export const set_daily_draft = mutation({
  args: { p_instance_id: v.string(), p_has_draft: v.boolean() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const instance = await getByUuid(ctx, "daily_question_instances", uuidArg(args.p_instance_id));
    if (
      !instance ||
      instance.status === "shuffled" ||
      isTopicInstance(instance) ||
      !(await canAccessCoupleContent(ctx, userId, instance.couple_id))
    ) {
      return fail("42501", "active entitled couple access is required");
    }
    await setPresent(ctx, dailyDraftRoom(instance.couple_id, instance.id), userId, args.p_has_draft, DAILY_DRAFT_TIMEOUT_MS);
    return null;
  },
});

// ---- answers ----

export const submit_daily_answer = readerMutation("daily:submit_daily_answer", {
  args: { p_instance_id: v.string(), p_payload: v.any(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const operation = operationFrom(args);
    const instanceId = uuidArg(args.p_instance_id);
    if ((await findFirstDayDraft(ctx, userId))?.gift_instance_id === instanceId) {
      return fail("23505", "a first day answer is waiting for verification");
    }
    return await submitDailyAnswer(ctx, userId, instanceId, args.p_payload, operation);
  },
});

// ---- answer reads ----

/** `p_before` is the `next_before` of the page before. Without it, the newest page. */
const historyPageArgs = { p_before: v.optional(v.union(v.null(), v.string())) };

/**
 * One page of the questions the caller answered, as `{ rows, next_before }`. Pages go by the
 * caller's own answers, newest first, and the app asks until `next_before` is null.
 */
export const get_daily_questions_history = readerQuery("daily:get_daily_questions_history", {
  args: historyPageArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const page = await getDailyQuestionsHistory(ctx, userId, coupleId, optionalTimestampArg(args.p_before));
    await addRoundInfo(ctx, userId, coupleId, page.rows);
    return page;
  },
});

/** Both partners' answers on the questions of the same page as `get_daily_questions_history`. */
export const get_daily_answer_history_details = readerQuery("daily:get_daily_answer_history_details", {
  args: historyPageArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    return await getDailyAnswerHistoryDetails(ctx, userId, coupleId, optionalTimestampArg(args.p_before));
  },
});

// ---- operator ----

/** Wipes today's answers, skips, and instances for a couple and seeds a fresh question. Run with `npx convex run`. */
export const reset_daily_challenge_for_testing = internalMutation({
  args: { p_couple_id: nullableString },
  handler: async (ctx, args) => {
    if (args.p_couple_id === null || args.p_couple_id === undefined) {
      return fail("22023", "p_couple_id is required");
    }
    return await resetDailyChallengeForCouple(ctx, uuidArg(args.p_couple_id));
  },
});
