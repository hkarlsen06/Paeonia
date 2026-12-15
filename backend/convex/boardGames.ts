import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation } from "./_generated/server";
import { readerMutation, readerQuery } from "./lib/protectedReader";
import { canAccessCoupleContent, getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import {
  boardGameView,
  enqueueBoardGamePush,
  getBoardGame,
  getBoardGameMark,
  patchBoardGame,
  pickBoardGamePhoto,
  rulesFor,
  type BoardGame,
} from "./lib/boardGameStore";
import { BOARD_GAME_KINDS, movers, replay } from "./lib/boardGames";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { getByUuid, omitNulls, withUpdatedAt } from "./lib/db";
import { fail } from "./lib/errors";
import { refuseEncryption } from "./lib/encryption";
import { consumeRateLimit } from "./lib/rateLimits";
import {
  markVisibleToPartner,
  MAX_MARK_BYTES,
  protectedBoardWrite,
  requireSealedMark,
  requireSealedStake,
} from "./lib/boardGameProtection";
import { dataEpoch, requireGameSettings, requirePartnerId } from "./lib/games";
import { newUuid, uuidArg } from "./lib/ids";
import { enqueueLockScreenRefreshForPartner, LOCK_SCREEN_REFRESH_DELAY_SECONDS } from "./lib/notifications";
import { LUDO_COLORS, type LudoColor } from "./lib/ludo";
import { applyCoupleActivity } from "./lib/streaks";
import { charLength } from "./lib/text";
import { pickReviewDemoMove } from "./lib/reviewDemoMoves";
import { nowIso } from "./lib/time";
import { literals } from "./lib/validators";

// Board games: Connect Four, Dots and Boxes and Ultimate Tic-Tac-Toe. The design is in
// docs/games/board-games.md. The pure rules are in lib/<camelKind>.ts and the database
// helpers are in lib/boardGameStore.ts. The server stores the move list and replays it.
//
// Every function needs an active, entitled couple member. Writes also refuse a user whose
// account deletion is pending.

const boardGameKind = literals(...BOARD_GAME_KINDS);
const nullableString = v.optional(v.union(v.null(), v.string()));
const ludoColor = literals(...LUDO_COLORS);

/** A stake is 1 to 60 characters on one line. */
const MAX_STAKE_CHARACTERS = 60;
/** A legacy mark is at most 48 KB of PKDrawing data, sent as base64. */
const MAX_MARK_BASE64_CHARS = (MAX_MARK_BYTES / 3) * 4;

// --- Shared lookups ---------------------------------------------------------

/** The active partner of `userId`, or null. */
async function findPartnerId(ctx: ReaderCtx, coupleId: string, userId: string): Promise<string | null> {
  return (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id ?? null;
}

/**
 * The game, for a caller who may access its couple. Fails with 42501 otherwise. A game that is gone,
 * such as after a restore of the server, fails with 40001, so the phone drops the action instead of
 * retrying it forever.
 */
async function requireBoardGameById(ctx: ReaderCtx, userId: string, gameId: string): Promise<BoardGame> {
  const game = await getByUuid(ctx, "board_games", gameId);
  if (!game) return fail("40001", "the game has changed");
  if (!(await canAccessCoupleContent(ctx, userId, game.couple_id))) {
    return fail("42501", "active entitled game access is required");
  }
  return game;
}

/** Fails with 40001 when the phone's copy of the game is not the current one. */
function assertCurrentVersion(game: BoardGame, expectedVersion: number): void {
  if (game.version !== expectedVersion) fail("40001", "the game has changed");
}

// --- Reads ------------------------------------------------------------------

/**
 * The couple's board games for the caller, in the order connect_four, dots_and_boxes,
 * ultimate_tic_tac_toe, ludo. A game the couple has not started is missing from `games`. The query does
 * not read the clock, so subscribe to it after `ensure_board_game`.
 *
 * Each game: `{ id, kind, game_number, status, version, first_user_id, moves, turn_user_id,
 * winner_user_id, win_line, stake, stake_revision, stake_by_user_id, photo_media_asset_id, my_wins, partner_wins,
 * draws, games_finished, previous, started_at, finished_at, turn_started_at, updated_at }`.
 * `turn_user_id` is null once the game is finished and `winner_user_id` is null for a draw. A photo id
 * is null once its memory is gone. `my_color` and `partner_color` are the Ludo piece colors (`pink`, `lavender`,
 * `gold` or `sky`) and are null in the other games. `previous` is the last finished game after a rematch:
 * `{ game_number, first_user_id, moves, winner_user_id, win_line, stake, stake_revision, photo_media_asset_id, finished_at }`.
 * An enrolled couple's stake is sealed (see `lib/boardGameProtection.ts`) and `stake_revision` names its binding.
 */
export const get_board_games = readerQuery("boardGames:get_board_games", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const partnerId = await findPartnerId(ctx, coupleId, userId);
    const games = [];
    for (const kind of BOARD_GAME_KINDS) {
      const game = await getBoardGame(ctx, coupleId, kind);
      if (game) games.push(await boardGameView(ctx, game, userId, partnerId));
    }
    return { user_id: userId, partner_user_id: partnerId, couple_id: coupleId, data_epoch: dataEpoch(), games };
  },
});

/**
 * Both marks of the couple, each as `{ drawing, drawing_revision, updated_at }` or null while that
 * partner has none. `drawing` is base64 PKDrawing data for a legacy couple and the sealed mark with its
 * `drawing_revision` for an enrolled one. A personal mark, saved before the partner joined, is null for
 * the partner. It is its own subscription, so a move never resends the drawings.
 */
export const get_board_game_marks = readerQuery("boardGames:get_board_game_marks", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const partnerId = await findPartnerId(ctx, coupleId, userId);
    const mark = async (markUserId: string | null) => {
      const row = markUserId ? await getBoardGameMark(ctx, coupleId, markUserId) : null;
      if (!row || (markUserId !== userId && !markVisibleToPartner(row.drawing))) return null;
      return { drawing: row.drawing, drawing_revision: row.drawing_revision ?? null, updated_at: row.updated_at };
    };
    return { user_id: userId, mine: await mark(userId), partner: await mark(partnerId) };
  },
});

/** The most finished games one history page returns. */
const MAX_HISTORY_PAGE = 50;

/**
 * The couple's finished games of one kind, newest first. `p_before_game_number` is the cursor, and
 * `next_before_game_number` is null on the last page. The limit is capped at 50.
 *
 * Result: `{ games, next_before_game_number }`. A game is `{ game_id, game_number, first_user_id, moves,
 * winner_user_id, win_line, stake, stake_revision, started_at, finished_at }`. `winner_user_id` is null for a
 * draw. `game_id` is null on games finished before it was kept. A sealed stake has a `stake_revision`.
 */
export const get_board_game_history = readerQuery("boardGames:get_board_game_history", {
  args: { p_kind: boardGameKind, p_before_game_number: v.optional(v.union(v.null(), v.number())), p_limit: v.number() },
  handler: readBoardGameHistory,
});

export async function readBoardGameHistory(
  ctx: ReaderCtx, args: { p_kind: BoardGame["kind"]; p_before_game_number?: number | null; p_limit: number },
) {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  if (!Number.isFinite(args.p_limit) || args.p_limit < 1) fail("23514", "limit must be 1 or more");
  const before = args.p_before_game_number ?? Number.MAX_SAFE_INTEGER;
  if (Number.isNaN(before)) fail("23514", "game number cursor must be a number");
  const limit = Math.min(Math.floor(args.p_limit), MAX_HISTORY_PAGE);

  const rows = await ctx.db
    .query("board_game_history")
    .withIndex("by_couple_id_kind_game_number", (q) =>
      q.eq("couple_id", coupleId).eq("kind", args.p_kind).lt("game_number", before),
    )
    .order("desc")
    .take(limit + 1);
  const games = rows.slice(0, limit).map((row) => ({
    game_id: row.game_id ?? null,
    game_number: row.game_number,
    first_user_id: row.first_user_id,
    moves: row.moves,
    winner_user_id: row.winner_user_id ?? null,
    win_line: row.win_line,
    stake: row.stake ?? null,
    stake_revision: row.stake_revision ?? null,
    started_at: row.started_at,
    finished_at: row.finished_at,
  }));
  return {
    games,
    next_before_game_number: rows.length > limit ? games[games.length - 1].game_number : null,
  };
}

// --- Starting a game --------------------------------------------------------

/**
 * Gets or creates the couple's game of this kind and returns it in the shape of `get_board_games`.
 * The caller is player one of a new game and moves first. A new Dots and Boxes game gets a random
 * photo the couple shared (see `pickBoardGamePhoto`). Needs the game settings, so the app runs setup before this.
 */
export const ensure_board_game = readerMutation("boardGames:ensure_board_game", {
  args: { p_kind: boardGameKind },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const partnerId = await requirePartnerId(ctx, coupleId, userId);
    const existing = await getBoardGame(ctx, coupleId, args.p_kind);
    if (existing) return await boardGameView(ctx, existing, userId, partnerId);

    await requireGameSettings(ctx, coupleId);
    const now = nowIso();
    await ctx.db.insert("board_games", {
      id: newUuid(),
      couple_id: coupleId,
      kind: args.p_kind,
      game_number: 1,
      status: "playing",
      first_user_id: userId,
      moves: [],
      turn_user_id: userId,
      win_line: [],
      colors_by_user: args.p_kind === "ludo" ? { [userId]: "pink", [partnerId]: "lavender" } : undefined,
      photo_media_asset_id: args.p_kind === "dots_and_boxes" ? await pickBoardGamePhoto(ctx, userId, coupleId) : undefined,
      wins_by_user: {},
      draws: 0,
      games_finished: 0,
      started_at: now,
      turn_started_at: now,
      version: 1,
      created_by_user_id: userId,
      created_at: now,
      updated_at: now,
    });
    return await boardGameView(ctx, (await getBoardGame(ctx, coupleId, args.p_kind))!, userId, partnerId);
  },
});

/** The game as the caller may see it now. Checks access again. */
async function currentBoardGameView(ctx: ReaderCtx, userId: string, gameId: string) {
  const game = await requireBoardGameById(ctx, userId, gameId);
  const partnerId = await requirePartnerId(ctx, game.couple_id, userId);
  return await boardGameView(ctx, game, userId, partnerId);
}

// --- Moves ------------------------------------------------------------------

/** A stake as the move brings it. A sealed one was verified before the operation ran. */
type StakeArg = { text: string | null; sealed: boolean; revision: string; gameNumber: number | undefined };

/**
 * The stake to store: null for none, the trimmed text, or the sealed value untouched. Fails with 23514 when
 * the stake is not allowed, and with 40001 when a sealed stake was written for another game number.
 */
function normalizeStake(stake: StakeArg, game: BoardGame, userId: string): string | null {
  if (stake.sealed) {
    if (stake.text === null) return null;
    if (stake.gameNumber !== game.game_number) fail("40001", "the game has changed");
    if (game.moves.length !== 0 || game.first_user_id !== userId) fail("23514", "that stake is not allowed");
    return stake.text;
  }
  const text = (stake.text ?? "").trim();
  if (text === "") return null;
  const allowed =
    game.moves.length === 0 &&
    game.first_user_id === userId &&
    charLength(text) <= MAX_STAKE_CHARACTERS &&
    !/[\n\r\u0085\u2028\u2029]/.test(text);
  if (!allowed) fail("23514", "that stake is not allowed");
  return text;
}

/**
 * The Ludo colors after `userId` picks `color` with a move, or undefined when the pick changes nothing.
 * A pick is ignored, never refused, when it is the partner's color or when the mover already moved in
 * this game, so a move is not lost over a color. Fails with 23514 outside Ludo.
 */
function pickedColors(
  game: BoardGame,
  userId: string,
  partnerId: string,
  color: LudoColor | null,
): Record<string, LudoColor> | undefined {
  if (color === null) return undefined;
  if (game.kind !== "ludo" || !game.colors_by_user) return fail("23514", "that color is not allowed");
  if (color === game.colors_by_user[userId] || color === game.colors_by_user[partnerId]) return undefined;
  const player = game.first_user_id === userId ? 1 : 2;
  if (movers(rulesFor(game.kind), game.moves)?.includes(player)) return undefined;
  return { ...game.colors_by_user, [userId]: color };
}

/**
 * Applies `move` for `userId`, whose turn it must be, and does everything an accepted move brings: the
 * game row, the history entry, the streak activity, the partner's push and the demo partner's reply.
 * The caller has checked the version. Fails like `make_move` does.
 */
async function playBoardMove(
  ctx: WriterCtx,
  game: BoardGame,
  userId: string,
  move: number,
  { stake: stakeArg, color: colorArg }: { stake: StakeArg | null; color: LudoColor | null },
): Promise<void> {
  if (game.status !== "playing") fail("40001", "the game has changed");
  if (game.turn_user_id !== userId) fail("42501", "it is not your turn");

  const rules = rulesFor(game.kind);
  const before = replay(rules, game.moves);
  if (before === null) return fail("XX000", "the stored game is not valid");
  const after = rules.apply(before, move);
  if (after === null) return fail("23514", "that move is not allowed");
  const stake = stakeArg ? normalizeStake(stakeArg, game, userId) : null;
  const stakeRevision = stake !== null && stakeArg?.sealed ? stakeArg.revision : undefined;

  const partnerId = await requirePartnerId(ctx, game.couple_id, userId);
  const colors = pickedColors(game, userId, partnerId, colorArg);
  const playerOneId = game.first_user_id;
  const playerTwoId = playerOneId === userId ? partnerId : userId;
  const now = nowIso();
  const outcome = rules.outcome(after);
  let turnPatch: Parameters<typeof patchBoardGame>[2];
  if (outcome) {
    const winnerId = outcome.winner === null ? undefined : outcome.winner === 1 ? playerOneId : playerTwoId;
    turnPatch = {
      status: "finished",
      turn_user_id: undefined,
      winner_user_id: winnerId,
      win_line: outcome.line,
      finished_at: now,
      games_finished: game.games_finished + 1,
      ...(winnerId === undefined
        ? { draws: game.draws + 1 }
        : { wins_by_user: { ...game.wins_by_user, [winnerId]: (game.wins_by_user[winnerId] ?? 0) + 1 } }),
      // A finished game waits for nobody, so the turn reminder must skip it.
      turn_reminder_sent_at: now,
    };
  } else {
    const nextUserId = rules.next(after) === 1 ? playerOneId : playerTwoId;
    // A Dots and Boxes extra turn stays with the mover and keeps the turn clock.
    turnPatch =
      nextUserId === userId
        ? { turn_user_id: nextUserId }
        : { turn_user_id: nextUserId, turn_started_at: now, turn_reminder_sent_at: undefined };
  }
  const updated = await patchBoardGame(ctx, game, {
    moves: [...game.moves, move],
    ...(stake === null ? {} : { stake, stake_by_user_id: userId, stake_revision: stakeRevision }),
    ...(colors ? { colors_by_user: colors } : {}),
    ...turnPatch,
  });
  if (updated.status === "finished") {
    await ctx.db.insert("board_game_history", {
      couple_id: updated.couple_id,
      game_id: updated.id,
      kind: updated.kind,
      game_number: updated.game_number,
      first_user_id: updated.first_user_id,
      moves: updated.moves,
      winner_user_id: updated.winner_user_id,
      win_line: updated.win_line,
      stake: updated.stake,
      stake_revision: updated.stake_revision,
      started_at: updated.started_at,
      finished_at: now,
    });
  }

  await applyCoupleActivity(ctx, {
    couple_id: game.couple_id,
    user_id: userId,
    couple_day_id: await getOrCreateCoupleDayAt(ctx, game.couple_id, now),
    activity_kind: "game_turn_completed",
    occurred_at: now,
    dedupe_key: `game_turn_completed:${game.id}:${game.game_number}:${updated.moves.length}`,
    metadata: { game_id: game.id, kind: game.kind },
  });
  // The turn passed (or the game ended) when the mover is no longer the one to move. A Dots and Boxes extra turn queues nothing.
  if (updated.turn_user_id !== userId) await enqueueBoardGamePush(ctx, updated, userId, partnerId);
  await scheduleReviewDemoTurn(ctx, updated);
}

/**
 * Plays one move: a column in Connect Four, a line in Dots and Boxes, a cell in Ultimate Tic-Tac-Toe.
 * It fails with 40001 `the game has changed` when `p_expected_version` is not the current version or
 * the game is over or gone, 42501 `it is not your turn`, and 23514 `that move is not allowed` for a move the
 * rules refuse. The starter can send `p_stake` with the first move only. An empty stake means none.
 * An enrolled starter sends the stake sealed as `board_stake` for `<game id>:<p_game_number>` and the move's
 * client operation id, and the server stores it as sent. A sealed stake for another game number fails with 40001.
 * In Ludo, `p_ludo_color` is the mover's color for this game. It counts only with the mover's first move of the
 * game and only when it is not the partner's color. Any other pick is ignored and the move goes through.
 * Returns the game in the shape of `get_board_games`, as it is now. A retry of the same operation
 * changes nothing and returns the game as it is now too. Every accepted move counts as the `game_turn_completed` streak activity.
 * A move that passes the turn queues `game_turn_ready` for the partner and a move that ends the game queues
 * `game_result` instead. A Dots and Boxes extra turn queues nothing. Both are skipped while the partner has
 * the game open, and their `round_id` is the turn token `<game number>:<move count>` (see `boardGameTurnToken`).
 * A move that ends the game also writes it to `board_game_history`. In an App Store review demo couple,
 * the demo partner answers a few seconds after each move that gives them the turn, and after a rematch they start.
 */
export const make_move = readerMutation("boardGames:make_move", {
  args: {
    p_game_id: v.string(),
    p_expected_version: v.number(),
    p_move: v.number(),
    p_stake: nullableString,
    p_game_number: v.optional(v.number()),
    p_ludo_color: v.optional(v.union(v.null(), ludoColor)),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const gameId = uuidArg(args.p_game_id);
    const stakeText = args.p_stake ?? null;
    const colorArg = args.p_ludo_color ?? null;
    // Access is checked on every call, a replay too, so a stored answer never outlives the couple.
    const found = await requireBoardGameById(ctx, userId, gameId);
    const sealed = await protectedBoardWrite(ctx, userId, stakeText);
    const revision = uuidArg(args.p_client_operation_id);
    // An empty legacy stake means none. A sealed stake is never trimmed or compared as text.
    if (sealed && stakeText !== null) {
      await requireSealedStake(
        ctx,
        { userId, coupleId: found.couple_id, gameId, gameNumber: args.p_game_number, revision },
        stakeText,
      );
    } else if (args.p_game_number !== undefined) return refuseEncryption();
    const stakeArg: StakeArg = { text: stakeText, sealed, revision, gameNumber: args.p_game_number };
    const request: unknown[] = ["make_board_game_move", gameId, args.p_expected_version, args.p_move, stakeText, colorArg];
    if (args.p_game_number !== undefined) request.push(args.p_game_number);

    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "make_board_game_move",
        scope: "games",
        request,
      }),
      async () => {
        const game = await requireBoardGameById(ctx, userId, gameId);
        assertCurrentVersion(game, args.p_expected_version);
        await playBoardMove(ctx, game, userId, args.p_move, { stake: stakeArg, color: colorArg });
        // The operation record keeps only this receipt, never the game's content.
        return { game_id: game.id };
      },
    );
    return await currentBoardGameView(ctx, userId, gameId);
  },
});

/**
 * Starts the next game on the same row once the current one is finished. The partner who did not
 * start the last game starts this one. The finished game moves to `previous`, and the stake is
 * cleared. Fails with 40001 for a stale version, so two taps at once start one game, and with 23514
 * `the game is not over` while the game is still playing. Queues `game_turn_ready` for the new starter when
 * that is the partner. Returns the new game.
 */
export const start_rematch = readerMutation("boardGames:start_rematch", {
  args: { p_game_id: v.string(), p_expected_version: v.number(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const gameId = uuidArg(args.p_game_id);
    await requireBoardGameById(ctx, userId, gameId);

    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "start_board_game_rematch",
        scope: "games",
        request: ["start_board_game_rematch", gameId, args.p_expected_version],
      }),
      async () => {
        const game = await requireBoardGameById(ctx, userId, gameId);
        assertCurrentVersion(game, args.p_expected_version);
        if (game.status !== "finished") fail("23514", "the game is not over");

        const partnerId = await requirePartnerId(ctx, game.couple_id, userId);
        const starterId = game.first_user_id === userId ? partnerId : userId;
        const now = nowIso();
        const updated = await patchBoardGame(ctx, game, {
          previous: omitNulls({
            game_number: game.game_number,
            first_user_id: game.first_user_id,
            moves: game.moves,
            winner_user_id: game.winner_user_id,
            win_line: game.win_line,
            stake: game.stake,
            stake_revision: game.stake_revision,
            photo_media_asset_id: game.photo_media_asset_id,
            finished_at: game.finished_at ?? game.updated_at,
          }),
          game_number: game.game_number + 1,
          status: "playing",
          first_user_id: starterId,
          moves: [],
          turn_user_id: starterId,
          winner_user_id: undefined,
          win_line: [],
          stake: undefined,
          stake_by_user_id: undefined,
          stake_revision: undefined,
          photo_media_asset_id: game.kind === "dots_and_boxes" ? await pickBoardGamePhoto(ctx, userId, game.couple_id) : undefined,
          started_at: now,
          finished_at: undefined,
          turn_started_at: now,
          turn_reminder_sent_at: undefined,
        });
        await scheduleReviewDemoTurn(ctx, updated);
        // The new starter moves next. Starting the game yourself needs no push.
        if (starterId !== userId) {
          await enqueueBoardGamePush(ctx, updated, userId, starterId);
          // No activity event is recorded for a rematch, so the partner's Lock Screen needs its own refresh.
          await enqueueLockScreenRefreshForPartner(ctx, {
            couple_id: game.couple_id,
            actor_user_id: userId,
            delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
          });
        }
        return { game_id: updated.id };
      },
    );
    return await currentBoardGameView(ctx, userId, gameId);
  },
});

// --- Review demo partner ----------------------------------------------------

/** The demo partner answers after a pause a person would take, so the reply is not instant. */
const DEMO_REPLY_MIN_MS = 3000;
const DEMO_REPLY_SPREAD_MS = 4000;

/**
 * Whether the turn is the App Store review demo partner's, the one account that never opens the app.
 * One indexed read, because every accepted move asks. This stays out of `lib/reviewAccess.ts` so
 * this query module's import graph stays small.
 */
async function isReviewDemoPartnerTurn(ctx: ReaderCtx, game: BoardGame): Promise<boolean> {
  if (game.status !== "playing" || game.turn_user_id === undefined) return false;
  const session = await ctx.db
    .query("review_access_sessions")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", game.couple_id))
    .first();
  return session?.seeded_partner_user_id === game.turn_user_id;
}

/** Queues the demo partner's reply when the turn is theirs. Call it after every change of whose turn it is. */
async function scheduleReviewDemoTurn(ctx: WriterCtx, game: BoardGame): Promise<void> {
  if (!(await isReviewDemoPartnerTurn(ctx, game))) return;
  await ctx.scheduler.runAfter(DEMO_REPLY_MIN_MS + Math.random() * DEMO_REPLY_SPREAD_MS, internal.boardGames.play_review_demo_turn, {
    p_game_id: game.id,
    p_version: game.version,
  });
}

/**
 * The demo partner's reply, queued by `scheduleReviewDemoTurn` for one version of a game. It plays
 * a move like the partner's phone would, and does nothing when that version is gone or the turn is not theirs.
 */
export const play_review_demo_turn = internalMutation({
  args: { p_game_id: v.string(), p_version: v.number() },
  handler: async (ctx, args) => {
    const game = await getByUuid(ctx, "board_games", args.p_game_id);
    if (!game || game.version !== args.p_version || !(await isReviewDemoPartnerTurn(ctx, game))) return;
    const state = replay(rulesFor(game.kind), game.moves);
    if (state === null) return fail("XX000", "the stored game is not valid");
    const move = pickReviewDemoMove(game.kind, state, Math.random);
    await playBoardMove(ctx, game, game.turn_user_id!, move, { stake: null, color: null });
  },
});

// --- Marks ------------------------------------------------------------------

/** The decoded size of a canonical base64 string, or null when the text is not base64. */
function base64ByteLength(text: string): number | null {
  if (text.length === 0 || text.length > MAX_MARK_BASE64_CHARS || text.length % 4 !== 0) return null;
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(text)) return null;
  const padding = text.endsWith("==") ? 2 : text.endsWith("=") ? 1 : 0;
  return (text.length / 4) * 3 - padding;
}

/**
 * Saves the caller's mark, base64 PKDrawing data that decodes to 1 to 49152 bytes, or removes it
 * when `p_drawing` is null. Fails with 23514 `that mark is not allowed` for anything else.
 * An enrolled caller sends the mark sealed as `board_mark` for their own user id and a fresh
 * `p_revision`: personal before the partner joins, shared with the couple afterwards.
 * Returns `{ updated_at }`, or null after a removal.
 */
export const set_board_game_mark = readerMutation("boardGames:set_board_game_mark", {
  args: { p_drawing: v.union(v.string(), v.null()), p_revision: v.optional(v.string()) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const existing = await getBoardGameMark(ctx, coupleId, userId);
    const sealed = await protectedBoardWrite(ctx, userId, args.p_drawing);
    let revision: string | undefined;
    if (sealed && args.p_drawing !== null) {
      const hasPartner = (await findPartnerId(ctx, coupleId, userId)) !== null;
      revision = await requireSealedMark(ctx, { userId, coupleId, hasPartner, revision: args.p_revision }, args.p_drawing);
    } else if (args.p_revision !== undefined) return refuseEncryption();

    if (args.p_drawing === null) {
      if (existing) {
        await consumeRateLimit(ctx, "boardGameMark", userId);
        await ctx.db.delete(existing._id);
      }
      return null;
    }
    if (!sealed && base64ByteLength(args.p_drawing) === null) return fail("23514", "that mark is not allowed");
    if (existing?.drawing === args.p_drawing) return { updated_at: existing.updated_at };
    await consumeRateLimit(ctx, "boardGameMark", userId);

    if (existing) {
      const patch = withUpdatedAt({ drawing: args.p_drawing, drawing_revision: revision });
      await ctx.db.patch(existing._id, patch);
      return { updated_at: patch.updated_at };
    }
    const now = nowIso();
    await ctx.db.insert("board_game_marks", {
      couple_id: coupleId,
      user_id: userId,
      drawing: args.p_drawing,
      drawing_revision: revision,
      created_at: now,
      updated_at: now,
    });
    return { updated_at: now };
  },
});
