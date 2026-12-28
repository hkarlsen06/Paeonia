import { getEntitledCoupleIdForUser, listActiveMembers } from "./access";
import { coupleDayAt } from "./coupleDays";
import { activeInstanceOfDay, visibleAnswersOf } from "./dailyQuestions";
import type { ReaderCtx } from "./db";
import { newestGame as newestMindMeldGame } from "./mindMeld";
import { getPiccanteGame, isPiccanteTurn } from "./piccante";
import { getCoupleStreakParticipationForDay, readCoupleStreak } from "./streaks";

// Everything the Lock Screen widgets show, in one read. It carries no question text, answer text,
// message text, profile, dates, or coordinates, because a widget can sit on a locked phone and has
// no archive key. The partner, dates, distance, battery and weather stay in the payload as empty.

/** Whether each partner answered the day's question. Null when the day has no question yet. */
async function dailyQuestionState(ctx: ReaderCtx, coupleDayId: string, userId: string, partnerId: string | null) {
  const instance = await activeInstanceOfDay(ctx, coupleDayId);
  if (!instance) return null;
  const answers = await visibleAnswersOf(ctx, instance.id);
  return {
    me_answered: answers.some((answer) => answer.user_id === userId),
    partner_answered: answers.some((answer) => answer.user_id === partnerId),
  };
}

type Turn = { kind: string; updated_at: string };

/**
 * The games where the caller is the one to act. Draw & Guess, Story Chain, Exquisite Corpse, Consensio,
 * Guess my spot and the board games store `turn_user_id`. Piccante keeps its turn in the round's state (`isPiccanteTurn`).
 * Mind Meld has no turns, so it counts when the partner locked in a word for the open round and the caller has not.
 */
async function myTurnGames(ctx: ReaderCtx, coupleId: string, userId: string): Promise<Turn[]> {
  const [draw, story, corpse, consensio, spot, boards, piccante, meld] = await Promise.all([
    ctx.db
      .query("games")
      .withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId).eq("kind", "draw_and_guess"))
      .first(),
    ctx.db.query("story_chain_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("exquisite_corpse_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("consensio_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("guess_my_spot_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("board_games").withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId)).collect(),
    getPiccanteGame(ctx, coupleId),
    newestMindMeldGame(ctx, coupleId),
  ]);

  const turns: Turn[] = [];
  if (draw?.turn_user_id === userId) turns.push({ kind: draw.kind, updated_at: draw.updated_at });
  if (story?.turn_user_id === userId) turns.push({ kind: "story_chain", updated_at: story.updated_at });
  if (corpse?.turn_user_id === userId) turns.push({ kind: "exquisite_corpse", updated_at: corpse.updated_at });
  if (consensio?.turn_user_id === userId) turns.push({ kind: "consensio", updated_at: consensio.updated_at });
  if (spot?.turn_user_id === userId) turns.push({ kind: "guess_my_spot", updated_at: spot.updated_at });
  for (const board of boards) {
    if (board.status === "playing" && board.turn_user_id === userId) {
      turns.push({ kind: board.kind, updated_at: board.updated_at });
    }
  }
  if (piccante && isPiccanteTurn(piccante, userId)) turns.push({ kind: "piccante", updated_at: piccante.updated_at });

  if (meld?.state === "playing") {
    const round = await ctx.db
      .query("mind_meld_rounds")
      .withIndex("by_game_id_round_number", (q) => q.eq("game_id", meld.id))
      .order("desc")
      .first();
    if (round?.state === "open") {
      const words = await ctx.db
        .query("mind_meld_words")
        .withIndex("by_round_id_user_id", (q) => q.eq("round_id", round.id))
        .collect();
      if (words.length === 1 && words[0].user_id !== userId) turns.push({ kind: "mind_meld", updated_at: round.updated_at });
    }
  }
  return turns;
}

/** The Lock Screen widget state for `userId` at `now`, or null when they have no active entitled couple. */
export async function readLockScreenState(ctx: ReaderCtx, userId: string, now: string) {
  const coupleId = await getEntitledCoupleIdForUser(ctx, userId);
  if (!coupleId) return null;
  const [members, window, streak, rawTurns] = await Promise.all([
    listActiveMembers(ctx, coupleId),
    // The day row appears with the first activity of the day. Before that, `coupleDayAt` gives its window.
    coupleDayAt(ctx, coupleId, now),
    readCoupleStreak(ctx, coupleId, now),
    myTurnGames(ctx, coupleId, userId),
  ]);
  // The extension has no archive key. Keep operational progress available without fetching a profile,
  // location, weather, birthdays or visits.
  const partnerId = members.find((member) => member.user_id !== userId)?.user_id ?? null;
  const existingDay = "id" in window ? window : null;
  const participation = existingDay
    ? await getCoupleStreakParticipationForDay(ctx, coupleId, userId, existingDay.id)
    : { current_user_contributed_today: false, partner_contributed_today: false };
  const dailyQuestion = existingDay ? await dailyQuestionState(ctx, existingDay.id, userId, partnerId) : null;

  const turns = rawTurns.sort((a, b) =>
    a.updated_at < b.updated_at ? 1 : a.updated_at > b.updated_at ? -1 : 0,
  );

  return {
    generated_at: now,
    couple_id: coupleId,
    partner: null,
    started_on: null,
    dates: { countdowns: [], birthdays: [], visits: [] },
    distance: null,
    battery: null,
    weather: null,
    couple_day: { local_date: window.local_date, starts_at: window.starts_at, ends_at: window.ends_at },
    streak: {
      current_count: streak.current_count,
      me_active_today: participation.current_user_contributed_today,
      partner_active_today: participation.partner_contributed_today,
      // Older builds still display earned rest on the Lock Screen.
      rest_starts_at: streak.rest_starts_at,
      rest_ends_at: streak.rest_ends_at,
    },
    daily_question: dailyQuestion,
    games: { my_turn_count: turns.length, first_my_turn_kind: turns[0]?.kind ?? null },
  };
}
