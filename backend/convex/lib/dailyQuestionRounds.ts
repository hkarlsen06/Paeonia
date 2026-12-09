import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx } from "./db";
import { getByUuid } from "./db";
import { instanceDay, isLive, type DailyQuestionRow, type LoadedDailyQuestion, visibleAnswersOf } from "./dailyQuestions";

/**
 * A couple has one chat per question. Each time the question comes back it is a new
 * round: one live daily question instance with at least one visible answer. The chat
 * shows every round, oldest first. These helpers find a question's rounds and answer
 * what the question rows need to know about them.
 */

export type QuestionRound = {
  day: Doc<"couple_days">;
  instance: Doc<"daily_question_instances">;
  /** The visible answers on the instance. */
  answers: Doc<"daily_question_answers">[];
};

/** Both partners have a visible answer in the round. */
export function isSharedRound(round: QuestionRound): boolean {
  return new Set(round.answers.map((answer) => answer.user_id)).size >= 2;
}

function compareRounds(a: QuestionRound, b: QuestionRound): number {
  return (
    (a.day.starts_at < b.day.starts_at ? -1 : a.day.starts_at > b.day.starts_at ? 1 : 0) ||
    (a.instance.created_at < b.instance.created_at ? -1 : a.instance.created_at > b.instance.created_at ? 1 : 0) ||
    a.instance._creationTime - b.instance._creationTime
  );
}

/**
 * Every round of one question in the couple, oldest first. A round is a live instance
 * with a visible answer, so an instance nobody answered is not a round.
 */
export async function loadQuestionRounds(
  ctx: ReaderCtx,
  coupleId: string,
  questionId: string,
  loaded: LoadedDailyQuestion[] = [],
  loadedByInstanceId?: Map<string, LoadedDailyQuestion>,
  dayCache?: Map<string, Promise<Doc<"couple_days"> | null>>,
): Promise<QuestionRound[]> {
  const instances = await ctx.db
    .query("daily_question_instances")
    .withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId).eq("question_id", questionId))
    .collect();
  const liveInstances = instances.filter(isLive);
  if (liveInstances.length === 0) return [];
  const lookup =
    loadedByInstanceId ??
    (loaded.length > 0 ? new Map(loaded.map((item) => [item.instance.id, item])) : undefined);
  const getDay = (instance: Doc<"daily_question_instances">) => {
    const dayId = instance.couple_day_id ?? instance.started_couple_day_id;
    if (dayId === undefined) return Promise.resolve(null);
    if (!dayCache) return instanceDay(ctx, instance);
    let pending = dayCache.get(dayId);
    if (!pending) {
      pending = getByUuid(ctx, "couple_days", dayId);
      dayCache.set(dayId, pending);
    }
    return pending;
  };
  const maybeRounds = await Promise.all(
    liveInstances.map(async (instance) => {
      const known = lookup?.get(instance.id);
      if (known) {
        return known.answers.length > 0 ? { day: known.day, instance, answers: known.answers } : null;
      }
      const [day, answers] = await Promise.all([getDay(instance), visibleAnswersOf(ctx, instance.id)]);
      if (!day || answers.length === 0) return null;
      return { day, instance, answers };
    }),
  );
  return maybeRounds
    .filter((round): round is QuestionRound => round !== null)
    .sort(compareRounds);
}

/** The thread of a couple's chat about a question, or null before anyone has written. */
export async function dailyQuestionThreadLink(ctx: ReaderCtx, coupleId: string, questionId: string) {
  return await ctx.db
    .query("daily_question_threads")
    .withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId).eq("question_id", questionId))
    .unique();
}

/**
 * Adds what the viewer needs to know about the other rounds of each row's question:
 * how many earlier days they answered it, the latest of those days, and whether the
 * question's chat can start. Same-day rounds do not count as earlier.
 */
export async function addRoundInfo(
  ctx: ReaderCtx,
  viewerId: string,
  coupleId: string,
  rows: DailyQuestionRow[],
  loaded: LoadedDailyQuestion[] = [],
): Promise<void> {
  if (rows.length === 0) return;
  const loadedByInstanceId = new Map(loaded.map((item) => [item.instance.id, item]));
  const uniqueQuestionIds = [...new Set(rows.map((row) => row.question_id))];
  const loadedRounds = await Promise.all(
    uniqueQuestionIds.map((questionId) => loadQuestionRounds(ctx, coupleId, questionId, loaded, loadedByInstanceId)),
  );
  const rounds = new Map<string, QuestionRound[]>();
  for (let i = 0; i < uniqueQuestionIds.length; i += 1) {
    rounds.set(uniqueQuestionIds[i]!, loadedRounds[i]!);
  }
  for (const row of rows) {
    const list = rounds.get(row.question_id)!;
    const earlier = list.filter(
      (round) => round.day.starts_at < row.starts_at && round.answers.some((answer) => answer.user_id === viewerId),
    );
    row.earlier_round_count = earlier.length;
    row.latest_earlier_round_local_date = earlier.at(-1)?.day.local_date ?? null;
    row.chat_available = list.some(isSharedRound);
  }
}
