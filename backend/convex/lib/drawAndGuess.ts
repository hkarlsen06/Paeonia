import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent, listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { encryptionRequired } from "./encryption";
import { pickWordChoices, WORD_DIFFICULTIES, type GameLanguage, type WordChoice, type WordDifficulty } from "./gameWords";
import type { GameBackend } from "./gameRegistry";
import { enqueueGamePush, remindEachTurn, requireGameSettings, TURN_REMINDER_AFTER_MS } from "./games";
import { charLength } from "./text";
import { gameDrawingDescription } from "./gameDrawingDescriptions";
import { addMs, nowIso } from "./time";

// Draw & Guess: its tables (games, game_moves, game_guesses, game_used_words),
// scoring, json shapes, and the hooks the shared games code calls (`drawAndGuessBackend` at the end).
// The registered functions are in convex/drawAndGuess.ts. Helpers every game shares are in games.ts.

export type Game = Doc<"games">;
export type GameMove = Doc<"game_moves">;

/** A correct guess within `withinMs` of first seeing the drawing earns `points`. Checked in order. */
export const SPEED_BONUS_TIERS = [
  { withinMs: 15_000, points: 2 },
  { withinMs: 30_000, points: 1 },
] as const;
/** The guesser's bonus for a correct first attempt. */
export const FIRST_TRY_BONUS_POINTS = 1;
/** Solves slower than this stay out of the average solve time. */
export const AVERAGE_SOLVE_MAX_MS = 10 * 60_000;
/** The most rounds one history page returns. */
export const MAX_HISTORY_PAGE = 50;
export const MAX_GUESS_LENGTH = 40;

// --- Sealed rounds ----------------------------------------------------------
//
// An encrypted couple's round holds its word and guesses only as `p1` envelopes, and the server
// decides a guess by comparing two keyed codes the phones made with the pair secret. The drawer's
// phone picks the three choices from the bundled catalog and the drawer's own sealed history, so the
// server never learns the offered words or which one was drawn. Bindings: `DrawGuessProtection.swift`.

export const SEALED_WORD_KIND = "draw_guess_word";
export const SEALED_GUESS_KIND = "draw_guess_guess";
export const WORD_HISTORY_KIND = "draw_guess_history";
/**
 * Every sealed word and guess is padded with trailing spaces to exactly this many UTF-8 bytes,
 * room for 40 characters of 4 bytes, so its length says nothing about the word.
 */
export const SEALED_TEXT_BYTES = 160;
export const MAX_WORD_HISTORY_BYTES = 65_536;
/** `authenticationCode` output: HMAC-SHA256 in lowercase hex. */
export const ANSWER_TAG = /^[0-9a-f]{64}$/;

/** A round whose word is sealed. Every write to it must be sealed too. */
export function isSealedRound(move: Pick<GameMove, "sealed_word">): boolean {
  return move.sealed_word !== undefined;
}

/** Whether a turn for this drawer is offered on the phone instead of from `game_used_words`. */
export async function drawerPicksOnDevice(ctx: ReaderCtx, drawerUserId: string): Promise<boolean> {
  return await encryptionRequired(ctx, drawerUserId);
}

// --- Lookups ----------------------------------------------------------------

export async function getGame(ctx: ReaderCtx, coupleId: string, kind: Game["kind"]): Promise<Game | null> {
  return await ctx.db
    .query("games")
    .withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId).eq("kind", kind))
    .unique();
}

export async function getMovesByGame(ctx: ReaderCtx, gameId: string, take: number): Promise<GameMove[]> {
  return await ctx.db
    .query("game_moves")
    .withIndex("by_game_id_round_number", (q) => q.eq("game_id", gameId))
    .order("desc")
    .take(take);
}

/**
 * The most attempts one round takes. Far more than a person tries before "Show me", and it keeps
 * every attempt of a round small enough to send with the round.
 */
export const MAX_ATTEMPTS = 200;

/** Every move of a couple, oldest first by index order. Fine at this scale: one couple plays a few rounds a day. */
export async function getMovesByCouple(ctx: ReaderCtx, coupleId: string): Promise<GameMove[]> {
  return await ctx.db
    .query("game_moves")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .collect();
}

/** Every attempt of a round, oldest first. A round holds at most `MAX_ATTEMPTS`. */
export async function listGuesses(ctx: ReaderCtx, moveId: string): Promise<Doc<"game_guesses">[]> {
  return await ctx.db
    .query("game_guesses")
    .withIndex("by_move_id_created_at", (q) => q.eq("move_id", moveId))
    .take(MAX_ATTEMPTS);
}

// --- Words ------------------------------------------------------------------

/**
 * Picks the three words for a turn and marks them as seen. A difficulty whose words
 * were all seen starts over: its used rows are deleted first.
 */
export async function drawWordChoices(
  ctx: WriterCtx,
  game: Pick<Game, "id" | "couple_id">,
  language: GameLanguage,
): Promise<WordChoice[]> {
  const rows = {} as Record<WordDifficulty, Doc<"game_used_words">[]>;
  const used = {} as Record<WordDifficulty, Set<string>>;
  for (const difficulty of WORD_DIFFICULTIES) {
    rows[difficulty] = await ctx.db
      .query("game_used_words")
      .withIndex("by_game_id_language_difficulty", (q) =>
        q.eq("game_id", game.id).eq("language", language).eq("difficulty", difficulty),
      )
      .collect();
    used[difficulty] = new Set(rows[difficulty].map((row) => row.word_id));
  }
  const { choices, reset } = pickWordChoices(language, used);
  for (const difficulty of reset) {
    for (const row of rows[difficulty]) await ctx.db.delete(row._id);
  }
  const now = nowIso();
  for (const choice of choices) {
    await ctx.db.insert("game_used_words", {
      game_id: game.id,
      couple_id: game.couple_id,
      language,
      difficulty: choice.difficulty,
      word_id: choice.word_id,
      created_at: now,
    });
  }
  return choices;
}

// --- Writes -----------------------------------------------------------------

/** Patches a game row and bumps `version`. */
export async function patchGame(ctx: WriterCtx, game: Game, patch: Partial<Omit<Game, "_id" | "_creationTime">>): Promise<Game> {
  const next = { ...patch, version: game.version + 1, updated_at: nowIso() };
  await ctx.db.patch(game._id, next);
  return (await ctx.db.get(game._id))!;
}

export async function patchMove(ctx: WriterCtx, move: GameMove, patch: Partial<Omit<GameMove, "_id" | "_creationTime">>): Promise<GameMove> {
  const next = { ...move, ...patch };
  const chatResultAvailable = (next.state === "solved" || next.state === "missed") && next.drawing_media_asset_id !== undefined && next.ended_at !== undefined;
  await ctx.db.patch(move._id, { ...patch, chat_result_available: chatResultAvailable, updated_at: nowIso() });
  return (await ctx.db.get(move._id))!;
}

/** Starts a turn for `drawerUserId`: new choices, fresh reminder clock. */
export async function beginTurn(
  ctx: WriterCtx,
  game: Game,
  drawerUserId: string,
  extra: Partial<Omit<Game, "_id" | "_creationTime">> = {},
): Promise<Game> {
  const settings = await requireGameSettings(ctx, game.couple_id);
  const onDevice = await drawerPicksOnDevice(ctx, drawerUserId);
  return await patchGame(ctx, game, {
    ...extra,
    state: "choosing_word",
    turn_user_id: drawerUserId,
    turn_number: game.turn_number + 1,
    word_choices: onDevice ? undefined : await drawWordChoices(ctx, game, settings.language),
    turn_started_at: nowIso(),
    turn_reminder_sent_at: undefined,
  });
}

/** The speed bonus for a solve time: 2 within 15 seconds, 1 within 30, else 0. */
export function speedBonusForSolveMs(solveMs: number): number {
  return SPEED_BONUS_TIERS.find((tier) => solveMs <= tier.withinMs)?.points ?? 0;
}

/**
 * The server's own speed bonus and solve time for a correct guess, used when the phone sent no
 * claim. A guesser who watches live first sees the drawing at the drawer's first stroke, so the
 * clock runs while the partner draws.
 */
export function scoreSolve(
  move: Pick<GameMove, "guesser_first_seen_at">,
  solvedAt: string,
): { speedBonus: number; solveMs: number | undefined } {
  if (move.guesser_first_seen_at === undefined) return { speedBonus: 0, solveMs: undefined };
  const solveMs = Math.max(0, Date.parse(solvedAt) - Date.parse(move.guesser_first_seen_at));
  return { speedBonus: speedBonusForSolveMs(solveMs), solveMs };
}

/** Whether a solve with no hints beat every earlier hint-free solve by the same guesser. Needs at least one earlier one. */
export function isPersonalBest(
  moves: Pick<GameMove, "guesser_user_id" | "state" | "hints_used" | "solve_ms">[],
  guesserId: string,
  solveMs: number,
): boolean {
  const earlier = moves.filter(
    (move) =>
      move.guesser_user_id === guesserId &&
      move.state === "solved" &&
      (move.hints_used ?? 0) === 0 &&
      move.solve_ms !== undefined,
  );
  return earlier.length > 0 && earlier.every((move) => solveMs < move.solve_ms!);
}

/** One player's numbers across the couple's rounds. See `get_draw_and_guess_records`. */
export function playerRecords(moves: GameMove[], userId: string) {
  const solves = moves.filter((move) => move.guesser_user_id === userId && move.state === "solved");
  const timed = solves.filter((move) => (move.hints_used ?? 0) === 0 && move.solve_ms !== undefined);
  const average = timed.filter((move) => move.solve_ms! <= AVERAGE_SOLVE_MAX_MS);
  const fastest = timed.reduce<GameMove | null>((best, move) => (best === null || move.solve_ms! < best.solve_ms! ? move : best), null);
  return {
    user_id: userId,
    solves: solves.length,
    first_try_solves: solves.filter((move) => (move.first_try_bonus ?? 0) > 0).length,
    average_solve_ms: average.length === 0 ? null : Math.round(average.reduce((sum, move) => sum + move.solve_ms!, 0) / average.length),
    fastest_solve_ms: fastest?.solve_ms ?? null,
    fastest_solve_word: fastest?.word ?? null,
    // A sealed round's word, for the phone to open. Legacy rounds keep the old shape.
    ...(fastest?.sealed_word === undefined
      ? {}
      : {
          fastest_solve_sealed_word: {
            round_id: fastest.id, drawer_user_id: fastest.drawer_user_id, sealed_word: fastest.sealed_word,
          },
        }),
    drawings_solved: moves.filter((move) => move.drawer_user_id === userId && move.state === "solved").length,
  };
}

/** The letters of a word without spaces. A guesser can use at most this many minus 1 hints. */
export function wordLetterCount(word: string): number {
  return charLength(word.replaceAll(" ", ""));
}

// --- Reads ------------------------------------------------------------------

export function gameJson(game: Game, userId: string, partnerId: string | null) {
  return {
    id: game.id,
    kind: game.kind,
    state: game.state,
    turn_user_id: game.turn_user_id,
    turn_number: game.turn_number,
    current_round_id: game.current_round_id ?? null,
    shared_points: game.shared_points,
    my_points: game.points_by_user[userId] ?? 0,
    partner_points: partnerId ? (game.points_by_user[partnerId] ?? 0) : 0,
    turn_started_at: game.turn_started_at,
    version: game.version,
    created_at: game.created_at,
    updated_at: game.updated_at,
  };
}

/** The fields of a finished round that history, records, and the result screens share. */
export function roundOutcomeJson(move: GameMove) {
  return {
    solve_ms: move.solve_ms ?? null,
    speed_bonus: move.speed_bonus,
    first_try_bonus: move.first_try_bonus ?? 0,
    hints_used: move.hints_used ?? 0,
    personal_best: move.personal_best ?? false,
  };
}

/**
 * One round with its attempts. With `withAttempts` false, `attempts` is empty and `attempt_count` still holds the exact number.
 */
export async function roundJson(ctx: ReaderCtx, move: GameMove, withAttempts = true) {
  const guesses = withAttempts ? await listGuesses(ctx, move.id) : [];
  return {
    id: move.id,
    round_number: move.round_number,
    drawer_user_id: move.drawer_user_id,
    guesser_user_id: move.guesser_user_id,
    state: move.state,
    difficulty: move.difficulty,
    ...roundWordJson(move),
    points: move.points,
    drawing_media_asset_id: move.drawing_media_asset_id ?? null,
    drawing_accessibility_text: await gameDrawingDescription(ctx, move.drawing_media_asset_id),
    drawing_submitted_at: move.drawing_submitted_at ?? null,
    started_at: move.started_at,
    guesser_first_seen_at: move.guesser_first_seen_at ?? null,
    ended_at: move.ended_at ?? null,
    ...roundOutcomeJson(move),
    /** When each partner dismissed the result. The app reads the field for its own role. */
    drawer_result_seen_at: move.drawer_result_seen_at ?? null,
    guesser_result_seen_at: move.guesser_result_seen_at ?? null,
    attempt_count: move.attempt_count,
    attempts: guesses.map((guess) => ({
      id: guess.id,
      user_id: guess.user_id,
      ...guessTextJson(guess),
      correct: guess.correct,
      created_at: guess.created_at,
    })),
  };
}

/** A legacy round's word, or a sealed round's envelope with `word` null. Never the answer tag. */
export function roundWordJson(move: Pick<GameMove, "word" | "sealed_word">) {
  return move.sealed_word === undefined ? { word: move.word ?? "" } : { word: null, sealed_word: move.sealed_word };
}

/** A legacy guess's text, or a sealed guess's envelope with `text` null. */
export function guessTextJson(guess: Pick<Doc<"game_guesses">, "text" | "sealed_text">) {
  return guess.sealed_text === undefined ? { text: guess.text ?? "" } : { text: null, sealed_text: guess.sealed_text };
}

// --- Hooks for the shared games code ----------------------------------------

/**
 * What the shared games code asks of Draw & Guess. Registered in `GAME_BACKENDS` (gameRegistry.ts).
 * Deleting the couple's rows leaves the drawing media to the couple media sweep in `cleanupCoupleContent`.
 */
export const drawAndGuessBackend: GameBackend = {
  /**
   * A turn push needs the round to still wait for this guesser, a reminder needs the reminded turn
   * to still be theirs, and a result push needs the solved round to still exist for its drawer.
   */
  async pushStillWanted(ctx, push, payload, recipientUserId) {
    const roundId = typeof payload.round_id === "string" ? payload.round_id : null;
    const gameId = typeof payload.game_id === "string" ? payload.game_id : null;
    switch (push) {
      case "game_turn_ready": {
        const move = roundId ? await getByUuid(ctx, "game_moves", roundId) : null;
        return move !== null && move.state === "guessing" && move.guesser_user_id === recipientUserId;
      }
      case "game_result": {
        const move = roundId ? await getByUuid(ctx, "game_moves", roundId) : null;
        return move !== null && move.state === "solved" && move.drawer_user_id === recipientUserId;
      }
      case "game_turn_reminder": {
        const game = gameId ? await getByUuid(ctx, "games", gameId) : null;
        // A new turn clears turn_reminder_sent_at, so a set value means the reminded turn still waits.
        return game !== null && game.turn_user_id === recipientUserId && game.turn_reminder_sent_at !== undefined;
      }
      case "game_invite":
        return true;
    }
  },

  coupleRows: [
    (ctx, coupleId) => ctx.db.query("games").withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_moves").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_guesses").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_used_words").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
  ],

  /**
   * The single reminder for a turn that waited 72 hours. `turn_reminder_sent_at` is set before
   * anything else and cleared only when a new turn begins, so a move never gets two reminders.
   */
  async sendDueTurnReminders(ctx, now, limit) {
    const due = await ctx.db
      .query("games")
      .withIndex("by_turn_reminder_sent_at_turn_started_at", (q) =>
        q.eq("turn_reminder_sent_at", undefined).lte("turn_started_at", addMs(now, -TURN_REMINDER_AFTER_MS)),
      )
      .take(limit);
    const sent = await remindEachTurn("draw_and_guess", due, async (game) => {
      await ctx.db.patch(game._id, { turn_reminder_sent_at: now });
      if (!(await canAccessCoupleContent(ctx, game.turn_user_id, game.couple_id))) return 0;
      const waiting = (await listActiveMembers(ctx, game.couple_id)).find((member) => member.user_id !== game.turn_user_id);
      return await enqueueGamePush(ctx, {
        kind: "game_turn_reminder",
        game_kind: game.kind,
        couple_id: game.couple_id,
        game_id: game.id,
        actor_user_id: waiting?.user_id ?? game.turn_user_id,
        recipient_user_id: game.turn_user_id,
        dedupe_key: `game_turn_reminder:${game.id}:${game.turn_started_at}`,
      });
    });
    return { sent, checked: due.length };
  },

  /**
   * The couple's one game, when it is the user's turn or one of the two newest rounds ended without
   * the user dismissing its result. A user outside both roles of a round has nothing to see.
   */
  async waitingFor(ctx, coupleId, userId) {
    const game = await getGame(ctx, coupleId, "draw_and_guess");
    if (!game) return [];
    if (game.turn_user_id === userId) return [{ kind: "draw_and_guess", key: `turn:${game.id}:${game.turn_started_at}` }];
    const unseen = (await getMovesByGame(ctx, game.id, 2)).find(
      (move) =>
        (move.state === "solved" || move.state === "missed") &&
        ((move.drawer_user_id === userId && move.drawer_result_seen_at === undefined) ||
          (move.guesser_user_id === userId && move.guesser_result_seen_at === undefined)),
    );
    return unseen ? [{ kind: "draw_and_guess", key: `result:${unseen.id}` }] : [];
  },

  /**
   * Words already offered for the open turn come from the old language. A drawer who picks on the
   * phone gets choices for the new language from the settings in the next read.
   */
  async onLanguageChanged(ctx, coupleId, language) {
    const game = await getGame(ctx, coupleId, "draw_and_guess");
    if (game?.state === "choosing_word" && !(await drawerPicksOnDevice(ctx, game.turn_user_id))) {
      await patchGame(ctx, game, { word_choices: await drawWordChoices(ctx, game, language) });
    }
  },
};
