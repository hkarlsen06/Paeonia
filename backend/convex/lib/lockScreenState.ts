import type { Doc } from "../_generated/dataModel";
import { getEntitledCoupleIdForUser, listActiveMembers } from "./access";
import { coupleDayAt, userLocalDate } from "./coupleDays";
import { activeInstanceOfDay, visibleAnswersOf } from "./dailyQuestions";
import type { ReaderCtx } from "./db";
import { getByUuid } from "./db";
import { encryptionRequired } from "./encryption";
import { newestGame as newestMindMeldGame } from "./mindMeld";
import { nameAndSourceForViewer } from "./partnerNames";
import { isSharingUnpaused, locationPreference, shownPartnerTimeZone } from "./locationPause";
import { partnerStatusFor } from "./memberStatus";
import { findProfile } from "./profiles";
import { getCoupleStreakParticipationForDay, readCoupleStreak } from "./streaks";
import { addDaysToDate } from "./time";
import { distanceMeters, hasCoordinates } from "./together";
import { openVisits } from "./visits";

// Everything the Lock Screen widgets show, in one read. It carries no question text, answer text,
// message text, or coordinates, because a widget can sit on a locked phone. The partner's weather
// names no place.

/**
 * Every countdown still worth showing, both birthdays, and the visits that are not over, as stored, for
 * the Lock Screen and Home Screen countdown widgets. The person picks one of them in the Home Screen widget's settings.
 * The server sends no "next" date. The phone works out the next occurrence of a birthday or a repeating
 * countdown from its own calendar, so the widgets move on at midnight without a new fetch. A countdown
 * carries `created_at`, because the Lock Screen progress bar of a one-off countdown, or of a repeating one
 * before its first occurrence, starts there.
 */
async function coupleDates(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
  now: string,
  members: Doc<"couple_members">[],
) {
  const [localDate, rows] = await Promise.all([
    userLocalDate(ctx, userId, now),
    ctx.db
      .query("countdowns")
      .withIndex("by_couple_id_deleted_at", (q) => q.eq("couple_id", coupleId).eq("deleted_at", undefined))
      .collect(),
  ]);
  const earliest = addDaysToDate(localDate, -1);
  // A one-off countdown that is over has nothing left to show. A repeating one always has a next day.
  const countdowns = rows
    .filter((row) => row.repeats !== undefined || row.target_date >= earliest)
    .sort((a, b) => (a.target_date !== b.target_date ? (a.target_date < b.target_date ? -1 : 1) : a.id < b.id ? -1 : 1))
    .map((row) => ({
      id: row.id,
      title: row.title,
      target_date: row.target_date,
      repeats: row.repeats ?? null,
      created_at: row.created_at,
    }));
  const birthdays = members
    .filter((member) => member.birthday !== undefined)
    .map((member) => ({ is_mine: member.user_id === userId, birthday: member.birthday! }));
  // The countdown widgets count down to the start of the next visit. The phone picks it on its own day.
  const visits = (await openVisits(ctx, coupleId, earliest)).map((row) => ({
    id: row.id,
    start_date: row.start_date,
    end_date: row.end_date,
    created_at: row.created_at,
  }));
  return { countdowns, birthdays, visits };
}

/**
 * The distance between the partners, only while both share their location and both have a stored
 * fix. A viewer on pause sees no distance, since sharing is mutual. A partner on pause still counts
 * as sharing, so the viewer keeps the last distance and its age and is not told about the pause.
 */
async function distanceBetween(ctx: ReaderCtx, coupleId: string, userId: string, partnerId: string) {
  const [myPref, partnerPref] = await Promise.all([
    locationPreference(ctx, coupleId, userId),
    locationPreference(ctx, coupleId, partnerId),
  ]);
  if (!isSharingUnpaused(myPref) || partnerPref?.is_enabled !== true) return null;
  const [mine, theirs] = await Promise.all([
    ctx.db
      .query("latest_partner_locations")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
      .unique(),
    ctx.db
      .query("latest_partner_locations")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", partnerId))
      .unique(),
  ]);
  if (!mine || !theirs || !hasCoordinates(mine) || !hasCoordinates(theirs)) return null;
  return {
    meters: distanceMeters(mine, theirs),
    as_of: mine.captured_at < theirs.captured_at ? mine.captured_at : theirs.captured_at,
  };
}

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
 * Guess my spot and the board games store `turn_user_id`. Mind Meld has no turns, so it counts when the partner locked in a
 * word for the open round and the caller has not.
 */
async function myTurnGames(ctx: ReaderCtx, coupleId: string, userId: string): Promise<Turn[]> {
  const [draw, story, corpse, consensio, spot, boards, meld] = await Promise.all([
    ctx.db
      .query("games")
      .withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId).eq("kind", "draw_and_guess"))
      .first(),
    ctx.db.query("story_chain_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("exquisite_corpse_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("consensio_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("guess_my_spot_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).first(),
    ctx.db.query("board_games").withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId)).collect(),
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
  const [couple, members, window, streak, rawTurns] = await Promise.all([
    getByUuid(ctx, "couples", coupleId),
    listActiveMembers(ctx, coupleId),
    // The day row appears with the first activity of the day. Before that, `coupleDayAt` gives its window.
    coupleDayAt(ctx, coupleId, now),
    readCoupleStreak(ctx, coupleId, now),
    myTurnGames(ctx, coupleId, userId),
  ]);
  // The extension has no archive key. Keep operational progress available without fetching a profile,
  // location, weather, birthdays or visits, even during an upgrade that still has old rows.
  const protectedAccount = await encryptionRequired(ctx, userId);
  const partnerId = members.find((member) => member.user_id !== userId)?.user_id ?? null;
  const visiblePartner = protectedAccount ? null : partnerId;
  const existingDay = "id" in window ? window : null;

  const [partnerProfile, partnerName, partnerTimeZone, participation, status, dates, distance, dailyQuestion] =
    await Promise.all([
      visiblePartner === null ? null : findProfile(ctx, visiblePartner),
      visiblePartner === null ? null : nameAndSourceForViewer(ctx, userId, visiblePartner),
      visiblePartner === null ? null : shownPartnerTimeZone(ctx, coupleId, visiblePartner),
      existingDay
        ? getCoupleStreakParticipationForDay(ctx, coupleId, userId, existingDay.id)
        : Promise.resolve({ current_user_contributed_today: false, partner_contributed_today: false }),
      visiblePartner === null ? null : partnerStatusFor(ctx, coupleId, userId, visiblePartner),
      protectedAccount ? { countdowns: [], birthdays: [], visits: [] } : coupleDates(ctx, coupleId, userId, now, members),
      visiblePartner === null ? null : distanceBetween(ctx, coupleId, userId, visiblePartner),
      existingDay ? dailyQuestionState(ctx, existingDay.id, userId, partnerId) : Promise.resolve(null),
    ]);

  const turns = rawTurns.sort((a, b) =>
    a.updated_at < b.updated_at ? 1 : a.updated_at > b.updated_at ? -1 : 0,
  );

  return {
    generated_at: now,
    ...(protectedAccount ? { couple_id: coupleId } : {}),
    partner: partnerProfile
      ? {
          // The viewer's nickname for the partner when set. The widget shows a nickname whole and cuts a
          // profile name to its first word.
          name: partnerName?.name ?? null,
          uses_nickname: partnerName?.usesNickname ?? false,
          time_zone_id: partnerTimeZone,
        }
      : null,
    started_on: protectedAccount ? null : couple?.started_on ?? null,
    dates,
    distance,
    // The partner's battery and weather, as the Us tab shows them. Each carries its `reported_at`, and
    // the widget hides one that is too old.
    battery: status?.battery ?? null,
    weather: status?.weather ?? null,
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
