import { v } from "convex/values";
import { readerMutation, readerQuery } from "./lib/protectedReader";
import { canAccessCoupleContent, getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import type { ReaderCtx } from "./lib/db";
import { getByUuid } from "./lib/db";
import {
  ANSWER_TAG,
  beginTurn,
  drawerPicksOnDevice,
  drawWordChoices,
  FIRST_TRY_BONUS_POINTS,
  gameJson,
  getGame,
  getMovesByCouple,
  getMovesByGame,
  guessTextJson,
  isPersonalBest,
  isSealedRound,
  listGuesses,
  MAX_ATTEMPTS,
  MAX_GUESS_LENGTH,
  MAX_HISTORY_PAGE,
  MAX_WORD_HISTORY_BYTES,
  patchGame,
  patchMove,
  playerRecords,
  roundJson,
  roundOutcomeJson,
  roundWordJson,
  scoreSolve,
  SEALED_GUESS_KIND,
  SEALED_TEXT_BYTES,
  SEALED_WORD_KIND,
  WORD_HISTORY_KIND,
  wordLetterCount,
  type Game,
  type GameMove,
} from "./lib/drawAndGuess";
import { encryptionRequired, refuseEncryption, requireSealed } from "./lib/encryption";
import { fail, uniqueViolation } from "./lib/errors";
import { favoritesByOrdinalDesc } from "./lib/favoriteRows";
import { gameDrawingDescription } from "./lib/gameDrawingDescriptions";
import { DIFFICULTY_POINTS, normalizeCustomWord, normalizeWordText } from "./lib/gameWords";
import { dataEpoch, enqueueGamePush, getGameSettings, requireGameSettings, requirePartnerId, settingsJson } from "./lib/games";
import { newUuid, uuidArg } from "./lib/ids";
import { gameRoom, onlineUserIds } from "./lib/presence";
import { applyCoupleActivity } from "./lib/streaks";
import { charLength } from "./lib/text";
import { nowIso } from "./lib/time";
import { gameLanguage, literals } from "./lib/validators";
import { isUsableMediaAsset } from "./lib/mediaAssetState";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { requireMediaProtection } from "./lib/mediaEncryption";
import { refreshGameActivityTurns } from "./lib/liveActivities";

// Draw & Guess functions. The rules and decisions are in the paeonia-games skill and
// docs/games/draw-and-guess.md. Helpers are in lib/drawAndGuess.ts. Settings, invites, presence,
// and the relay ticket are shared by all games and live in games.ts.

const nullableString = v.optional(v.union(v.null(), v.string()));
/** The speed bonus tiers a phone can claim. */
const SPEED_BONUS_CLAIMS: readonly number[] = [0, 1, 2];

// --- Shared lookups ---------------------------------------------------------

/** The round and its game, for a caller who may access the couple. Fails with 42501 otherwise. */
async function requireRound(
  ctx: ReaderCtx,
  userId: string,
  roundId: string,
): Promise<{ move: GameMove; game: Game }> {
  const move = await getByUuid(ctx, "game_moves", roundId);
  const game = move ? await getByUuid(ctx, "games", move.game_id) : null;
  if (!move || !game || !(await canAccessCoupleContent(ctx, userId, move.couple_id))) {
    return fail("42501", "active entitled game access is required");
  }
  return { move, game };
}

async function requireGameById(ctx: ReaderCtx, userId: string, gameId: string): Promise<Game> {
  const game = await getByUuid(ctx, "games", gameId);
  if (!game || !(await canAccessCoupleContent(ctx, userId, game.couple_id))) {
    return fail("42501", "active entitled game access is required");
  }
  return game;
}

// --- Draw & Guess: the game and its screen -----------------------------------

/**
 * Gets or creates the couple's Draw & Guess game. The caller draws first. Needs the game
 * settings, so the app runs setup before this.
 */
export const ensure_draw_and_guess_game = readerMutation("drawAndGuess:ensure_draw_and_guess_game", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const existing = await getGame(ctx, coupleId, "draw_and_guess");
    if (existing) return { game_id: existing.id, created: false };

    await requirePartnerId(ctx, coupleId, userId);
    const settings = await requireGameSettings(ctx, coupleId);
    const id = newUuid();
    const now = nowIso();
    await ctx.db.insert("games", {
      id,
      couple_id: coupleId,
      kind: "draw_and_guess",
      state: "choosing_word",
      turn_user_id: userId,
      turn_number: 1,
      word_choices: (await drawerPicksOnDevice(ctx, userId))
        ? undefined
        : await drawWordChoices(ctx, { id, couple_id: coupleId }, settings.language),
      shared_points: 0,
      points_by_user: {},
      turn_started_at: now,
      version: 1,
      created_by_user_id: userId,
      created_at: now,
      updated_at: now,
    });
    return { game_id: id, created: true };
  },
});

/**
 * Everything the Draw & Guess screen shows, for the caller. Subscribe to it after
 * `ensure_draw_and_guess_game`. It does not read the clock: the presence component marks a
 * closed screen offline, and the app decides what counts as a recent `last_invite_at`.
 */
export const get_draw_and_guess = readerQuery("drawAndGuess:get_draw_and_guess", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const settings = await getGameSettings(ctx, coupleId);
    const game = await getGame(ctx, coupleId, "draw_and_guess");
    const partner = (
      await ctx.db
        .query("couple_members")
        .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
        .collect()
    ).find((member) => member.user_id !== userId);
    const partnerId = partner?.user_id ?? null;

    const invite = await ctx.db
      .query("game_invites")
      .withIndex("by_couple_id_kind_sender_user_id", (q) =>
        q.eq("couple_id", coupleId).eq("kind", "draw_and_guess").eq("sender_user_id", userId),
      )
      .unique();
    const online = await onlineUserIds(ctx, gameRoom(coupleId, "draw_and_guess"));
    const choosing = game?.state === "choosing_word" && game.turn_user_id === userId;
    const onDevice = choosing && (await drawerPicksOnDevice(ctx, userId));

    // The latest round first. It is the current round, whatever its state. Only the first two carry
    // their attempts: the current round, and the round before it, whose result the phone may still
    // have to show. Older rounds are for stars and the drawing list, which need no attempts.
    const moves = game ? await getMovesByGame(ctx, game.id, 21) : [];
    const rounds = [];
    for (const [index, move] of moves.entries()) rounds.push(await roundJson(ctx, move, index < 2));

    return {
      user_id: userId,
      partner_user_id: partnerId,
      couple_id: coupleId,
      data_epoch: dataEpoch(),
      settings: settings ? settingsJson(settings) : null,
      game: game ? gameJson(game, userId, partnerId) : null,
      current_round: rounds[0] ?? null,
      recent_rounds: rounds.slice(1),
      // Only the drawer whose turn it is may see the three choices.
      choices:
        choosing && !onDevice
          ? (game.word_choices ?? []).map((choice) => ({
              difficulty: choice.difficulty,
              word_id: choice.word_id,
              word: choice.word,
              points: DIFFICULTY_POINTS[choice.difficulty],
            }))
          : null,
      // A drawer who picks on the phone gets the turn and their own sealed history instead.
      word_offer: onDevice
        ? { game_id: game.id, turn_number: game.turn_number, history: game.word_histories?.[userId] ?? null }
        : null,
      my_present: online.includes(userId),
      partner_present: partnerId !== null && online.includes(partnerId),
      last_invite_at: invite?.sent_at ?? null,
    };
  },
});

// --- Draw & Guess: the turn --------------------------------------------------

/**
 * Picks the word and starts the round. The round exists from this moment, so the partner can start guessing.
 *
 * A legacy drawer names an offered `p_word_id` or a `p_custom_word`. A drawer who picks on the phone
 * sends `p_sealed_word` (the answer for both phones), `p_word_tag` (the keyed code a correct guess
 * must match), the game language the choices came from, and `p_sealed_word_history`, their own
 * history with the three offered words added. Only `p_choice` is readable, for the points.
 */
export const pick_draw_word = readerMutation("drawAndGuess:pick_draw_word", {
  args: {
    p_game_id: v.string(),
    p_round_id: v.string(),
    p_choice: literals("easy", "medium", "hard", "custom"),
    p_custom_word: nullableString,
    /** The `word_id` of the offered choice the drawer saw. Required unless the choice is custom. */
    p_word_id: nullableString,
    p_language: v.optional(v.union(v.null(), gameLanguage)),
    p_sealed_word: nullableString,
    p_word_tag: nullableString,
    p_sealed_word_history: nullableString,
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const gameId = uuidArg(args.p_game_id);
    const roundId = uuidArg(args.p_round_id);
    const sealedWord = args.p_sealed_word ?? null;
    const sealed = sealedWord !== null || args.p_word_tag != null || args.p_sealed_word_history != null;
    if (sealed && (args.p_custom_word != null || args.p_word_id != null)) refuseEncryption();
    if (!sealed && (await encryptionRequired(ctx, userId))) refuseEncryption();
    if (sealed) {
      if (sealedWord === null || !ANSWER_TAG.test(args.p_word_tag ?? "")) refuseEncryption();
      if (args.p_choice !== "custom" && args.p_language == null) fail("23514", "word choice is out of date");
    }
    const customWord = !sealed && args.p_choice === "custom" ? normalizeCustomWord(args.p_custom_word ?? "") : null;
    const seenWordId = sealed || args.p_choice === "custom" ? "" : (args.p_word_id ?? "");
    const request = sealed
      ? ["pick_draw_word_sealed", gameId, roundId, args.p_choice, args.p_language ?? "", sealedWord, args.p_word_tag,
        args.p_sealed_word_history ?? ""]
      : ["pick_draw_word", gameId, roundId, args.p_choice, customWord ?? "", seenWordId];

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, { kind: "pick_draw_word", scope: "games", request }),
      async () => {
        const game = await requireGameById(ctx, userId, gameId);
        if (game.turn_user_id !== userId) fail("42501", "it is not your turn");
        if (game.state !== "choosing_word") fail("23514", "a word was already chosen for this turn");
        if (await getByUuid(ctx, "game_moves", roundId)) uniqueViolation("game_moves_pkey");
        const guesserId = await requirePartnerId(ctx, game.couple_id, userId);

        let word: { word?: string; word_id?: string; sealed_word?: string; word_tag?: string };
        let gamePatch: Partial<Game> = {};
        if (sealed) {
          // The choices change when the partner switches the game language. Never start a
          // round with a word the drawer didn't see.
          const settings = await requireGameSettings(ctx, game.couple_id);
          if (args.p_choice !== "custom" && args.p_language !== settings.language) {
            return fail("23514", "word choice is out of date");
          }
          const header = await requireSealed(ctx, sealedWord!, {
            userId, coupleId: game.couple_id, kind: SEALED_WORD_KIND, object: roundId, revision: roundId,
            audience: "s", maxBytes: SEALED_TEXT_BYTES,
          });
          if (header.size !== SEALED_TEXT_BYTES) refuseEncryption();
          word = { sealed_word: sealedWord!, word_tag: args.p_word_tag! };
          if (args.p_sealed_word_history != null) {
            await requireSealed(ctx, args.p_sealed_word_history, {
              userId, coupleId: null, kind: WORD_HISTORY_KIND, object: game.id, revision: roundId,
              audience: "p", maxBytes: MAX_WORD_HISTORY_BYTES,
            });
            gamePatch = {
              word_histories: { ...game.word_histories, [userId]: { revision: roundId, sealed: args.p_sealed_word_history } },
            };
          }
        } else if (customWord !== null) {
          word = { word: customWord };
        } else {
          const choice = game.word_choices?.find((item) => item.difficulty === args.p_choice);
          if (!choice) return fail("23514", "word choice is not available");
          // The choices change when the partner switches the game language. Never start a
          // round with a word the drawer didn't see.
          if (choice.word_id !== seenWordId) return fail("23514", "word choice is out of date");
          word = { word: choice.word, word_id: choice.word_id };
        }
        const points = DIFFICULTY_POINTS[args.p_choice];
        const now = nowIso();
        await ctx.db.insert("game_moves", {
          id: roundId,
          game_id: game.id,
          couple_id: game.couple_id,
          round_number: game.turn_number,
          drawer_user_id: userId,
          guesser_user_id: guesserId,
          state: "drawing",
          chat_result_available: false,
          difficulty: args.p_choice,
          ...word,
          points,
          started_at: now,
          speed_bonus: 0,
          attempt_count: 0,
          created_at: now,
          updated_at: now,
        });
        await patchGame(ctx, game, { ...gamePatch, state: "drawing", current_round_id: roundId, word_choices: undefined });
        return {
          round_id: roundId,
          round_number: game.turn_number,
          difficulty: args.p_choice,
          ...roundWordJson(word),
          points,
        };
      },
    );
  },
});

/**
 * The finished drawing as a usable `game-drawings` asset of this round, owned by the caller, sealed
 * whenever the caller's account requires it.
 */
async function assertDrawingAssetUsable(
  ctx: ReaderCtx,
  userId: string,
  move: GameMove,
  assetId: string,
): Promise<void> {
  const asset = await getByUuid(ctx, "media_assets", assetId);
  if (
    !asset ||
    asset.owner_user_id !== userId ||
    asset.couple_id !== move.couple_id ||
    asset.bucket !== "game-drawings" ||
    asset.expected_bucket !== "game-drawings" ||
    asset.reserved_parent_kind !== "game_move" ||
    asset.reserved_parent_id !== move.id ||
    asset.upload_purpose !== "game_drawing_payload" ||
    asset.media_type !== "drawing_payload" ||
    asset.expected_media_type !== "drawing_payload" ||
    !asset.storage_path.startsWith(`${move.couple_id}/${move.game_id}/rounds/${move.id}/`) ||
    !isUsableMediaAsset(asset) ||
    asset.upload_finalized_at === undefined
  ) {
    fail("23514", "game drawing asset is not usable");
  }
  const taken = await ctx.db
    .query("game_moves")
    .withIndex("by_drawing_media_asset_id", (q) => q.eq("drawing_media_asset_id", assetId))
    .first();
  if (taken) uniqueViolation("game_moves_drawing_media_asset_id_unique_idx");
  await requireMediaProtection(ctx, userId, asset!);
}

/**
 * Sends the drawing. A round in `drawing` moves to `guessing`, the partner's turn starts, and
 * the partner gets a push unless the game is open on their phone. A round the partner already
 * solved live only gets its drawing attached. Both count as the streak activity.
 */
export const submit_drawing = readerMutation("drawAndGuess:submit_drawing", {
  args: { p_round_id: v.string(), p_media_asset_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    const assetId = uuidArg(args.p_media_asset_id);

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "submit_drawing",
        scope: "games",
        request: ["submit_drawing", roundId, assetId],
      }),
      async () => {
        const { move, game } = await requireRound(ctx, userId, roundId);
        if (move.drawer_user_id !== userId) fail("42501", "only the drawer can send the drawing");
        if (move.drawing_media_asset_id !== undefined) fail("23505", "the drawing for this round was already sent");
        await assertDrawingAssetUsable(ctx, userId, move, assetId);

        const now = nowIso();
        const sent = await patchMove(ctx, move, {
          drawing_media_asset_id: assetId,
          drawing_submitted_at: now,
          ...(move.state === "drawing" ? { state: "guessing" as const } : {}),
        });
        if (move.state === "drawing") {
          await patchGame(ctx, game, {
            state: "guessing",
            turn_user_id: move.guesser_user_id,
            turn_started_at: now,
            turn_reminder_sent_at: undefined,
          });
          await enqueueGamePush(ctx, {
            kind: "game_turn_ready",
            game_kind: game.kind,
            couple_id: game.couple_id,
            game_id: game.id,
            round_id: move.id,
            actor_user_id: userId,
            recipient_user_id: move.guesser_user_id,
            dedupe_key: `game_turn_ready:${move.id}`,
            skipIfPresent: true,
          });
        }
        await applyCoupleActivity(ctx, {
          couple_id: game.couple_id,
          user_id: userId,
          couple_day_id: await getOrCreateCoupleDayAt(ctx, game.couple_id, now),
          activity_kind: "game_turn_completed",
          occurred_at: now,
          dedupe_key: `game_turn_completed:${move.id}`,
          metadata: { game_id: game.id, round_id: move.id, kind: "draw_and_guess" },
        });
        return { round_id: move.id, round_state: sent.state, drawing_submitted_at: now };
      },
    );
  },
});

/** Records when the guesser first saw the drawing. The first call wins. The speed bonus counts from it. */
/**
 * "Keep drawing": the drawer takes a sent drawing back to the canvas. The round returns to
 * `drawing` and the turn to the drawer, as before the send, and the sent file is queued for
 * deletion. It works until the round ends. To the guesser this looks like the drawer drawing
 * live, so guesses, hints and the first look stay. Sending again gives the turn back without a
 * second push, because the turn push is deduplicated per round.
 *
 * Result: `{ round_id, round_state }`. A round already back in drawing returns the same.
 */
export const reopen_drawing = readerMutation("drawAndGuess:reopen_drawing", {
  args: { p_round_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "reopen_drawing",
        scope: "games",
        request: ["reopen_drawing", roundId],
      }),
      async () => {
        const { move, game } = await requireRound(ctx, userId, roundId);
        if (move.drawer_user_id !== userId) fail("42501", "only the drawer can keep drawing");
        if (move.state === "drawing") return { round_id: move.id, round_state: move.state };
        if (move.state !== "guessing") fail("23514", "this round is already finished");

        const oldAssetId = move.drawing_media_asset_id;
        await patchMove(ctx, move, {
          state: "drawing",
          drawing_media_asset_id: undefined,
          drawing_submitted_at: undefined,
        });
        await patchGame(ctx, game, {
          state: "drawing",
          turn_user_id: userId,
          turn_started_at: nowIso(),
          turn_reminder_sent_at: undefined,
        });
        await queueOrphanedMediaAssetForDelete(ctx, oldAssetId);
        await refreshGameActivityTurns(ctx, game.couple_id, "draw_and_guess", userId);
        return { round_id: move.id, round_state: "drawing" as const };
      },
    );
  },
});

export const mark_round_seen = readerMutation("drawAndGuess:mark_round_seen", {
  args: { p_round_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const { move } = await requireRound(ctx, userId, uuidArg(args.p_round_id));
    if (move.guesser_user_id !== userId) fail("42501", "only the guesser can see this drawing");
    if (move.state !== "drawing" && move.state !== "guessing") return { guesser_first_seen_at: move.guesser_first_seen_at ?? null };
    if (move.guesser_first_seen_at !== undefined) return { guesser_first_seen_at: move.guesser_first_seen_at };
    const now = nowIso();
    await patchMove(ctx, move, { guesser_first_seen_at: now });
    return { guesser_first_seen_at: now };
  },
});

/** The longest solve time the server stores: 30 days. A longer claim is capped, never refused. */
const MAX_STORED_SOLVE_MS = 30 * 24 * 60 * 60 * 1000;

/**
 * Stores one attempt. A correct guess solves the round: the points are added, the bonuses
 * apply, and the next turn begins with the guesser as the drawer.
 *
 * The phone sends what the player saw. `p_speed_bonus` is the tier on screen when the guess was
 * made (0, 1, or 2), and `p_solve_ms` is the time since the player first saw the drawing, both on
 * the phone's clock. A guess can reach the server late (offline queue) or before `mark_round_seen`,
 * so the server clock alone would disagree with the screen. When the phone sends a value, the
 * server uses it. When it sends nothing, `scoreSolve` decides.
 *
 * `p_hints_used` counts the letters the phone's hints showed. The phone picks the letters. A
 * correct guess stores the count, and any hint zeroes the speed bonus and the first-try bonus.
 * A wrong guess ignores `p_hints_used`. The first-try bonus is +1 for a correct first attempt.
 *
 * A sealed round takes `p_guess_id`, `p_sealed_guess` and `p_guess_tag` instead of `p_guess`. The
 * guess is correct when its tag matches the drawer's, and the guess tag is not stored. The server
 * can't count the word's letters there, so it only caps the hint count at the longest guess.
 *
 * Result: `{ guess_id, correct, round_state, points, speed_bonus, first_try_bonus, hints_used,
 * personal_best, solve_ms, created_at }`. A wrong guess returns zeros, `false`, and a null solve time.
 */
export const submit_guess = readerMutation("drawAndGuess:submit_guess", {
  args: {
    p_round_id: v.string(),
    p_guess: v.optional(v.string()),
    p_guess_id: nullableString,
    p_sealed_guess: nullableString,
    p_guess_tag: nullableString,
    p_speed_bonus: v.optional(v.union(v.null(), v.number())),
    p_solve_ms: v.optional(v.union(v.null(), v.number())),
    p_hints_used: v.optional(v.union(v.null(), v.number())),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    const sealedGuess = args.p_sealed_guess ?? null;
    const sealed = sealedGuess !== null || args.p_guess_id != null || args.p_guess_tag != null;
    if (sealed && args.p_guess !== undefined) refuseEncryption();
    if (sealed && (sealedGuess === null || !ANSWER_TAG.test(args.p_guess_tag ?? ""))) refuseEncryption();
    const sealedGuessId = sealed ? uuidArg(args.p_guess_id ?? "") : null;
    if (!sealed && (await encryptionRequired(ctx, userId))) refuseEncryption();
    const guess = sealed ? "" : normalizeWordText(args.p_guess ?? "");
    if (!sealed && (guess === "" || charLength(guess) > MAX_GUESS_LENGTH)) fail("23514", "guess must be 1 to 40 characters");
    const claimedBonus = args.p_speed_bonus ?? null;
    const claimedSolveMs = args.p_solve_ms ?? null;
    const claimedHints = args.p_hints_used ?? null;
    if (claimedBonus !== null && !SPEED_BONUS_CLAIMS.includes(claimedBonus)) {
      fail("23514", "speed bonus must be 0, 1, or 2");
    }
    // A game waits as long as it needs, so a guess after a month away still counts. Only a
    // value that is not a time is refused.
    if (claimedSolveMs !== null && !(Number.isFinite(claimedSolveMs) && claimedSolveMs >= 0)) {
      fail("23514", "solve time must be a number of milliseconds from 0 up");
    }
    if (claimedHints !== null && !(Number.isInteger(claimedHints) && claimedHints >= 0)) {
      fail("23514", "hints used must be a whole number from 0 up");
    }

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "submit_guess",
        scope: "games",
        request: sealed
          ? ["submit_guess_sealed", roundId, sealedGuessId, sealedGuess, args.p_guess_tag, claimedBonus, claimedSolveMs, claimedHints]
          : ["submit_guess", roundId, guess, claimedBonus, claimedSolveMs, claimedHints],
      }),
      async () => {
        const { move, game } = await requireRound(ctx, userId, roundId);
        if (move.guesser_user_id !== userId) fail("42501", "only the guesser can guess");
        if (move.state !== "drawing" && move.state !== "guessing") fail("23514", "this round is already finished");
        // Legacy and sealed writes never mix in one round.
        if (sealed !== isSealedRound(move)) refuseEncryption();

        const now = nowIso();
        let correct: boolean;
        if (sealed) {
          const header = await requireSealed(ctx, sealedGuess!, {
            userId, coupleId: move.couple_id, kind: SEALED_GUESS_KIND, object: move.id, revision: sealedGuessId!,
            audience: "s", maxBytes: SEALED_TEXT_BYTES,
          });
          if (header.size !== SEALED_TEXT_BYTES) refuseEncryption();
          if ((await listGuesses(ctx, move.id)).some((row) => row.id === sealedGuessId)) uniqueViolation("game_guesses_pkey");
          correct = move.word_tag !== undefined && args.p_guess_tag === move.word_tag;
          if (correct && claimedHints !== null && claimedHints > MAX_GUESS_LENGTH - 1) {
            fail("23514", "hints used is more than the word allows");
          }
        } else {
          correct = guess === move.word;
          // A hint can reveal at most all letters but one, or the hints would give the word away.
          if (correct && claimedHints !== null && claimedHints > wordLetterCount(move.word ?? "") - 1) {
            fail("23514", "hints used is more than the word allows");
          }
        }
        if (move.attempt_count >= MAX_ATTEMPTS) fail("23514", "this round takes no more guesses");
        const firstAttempt = move.attempt_count === 0;
        const guessId = sealedGuessId ?? newUuid();
        await ctx.db.insert("game_guesses", {
          id: guessId,
          move_id: move.id,
          couple_id: move.couple_id,
          user_id: userId,
          ...(sealed ? { sealed_text: sealedGuess! } : { text: guess }),
          correct,
          created_at: now,
        });
        if (!correct) {
          await patchMove(ctx, move, { attempt_count: move.attempt_count + 1 });
          return {
            guess_id: guessId,
            correct,
            round_state: move.state,
            points: 0,
            speed_bonus: 0,
            first_try_bonus: 0,
            hints_used: 0,
            personal_best: false,
            solve_ms: null,
            created_at: now,
          };
        }

        const hintsUsed = claimedHints ?? 0;
        const scored = scoreSolve(move, now);
        const solveMs = claimedSolveMs === null ? scored.solveMs : Math.min(Math.round(claimedSolveMs), MAX_STORED_SOLVE_MS);
        const speedBonus = hintsUsed > 0 ? 0 : (claimedBonus ?? scored.speedBonus);
        const firstTryBonus = hintsUsed === 0 && firstAttempt ? FIRST_TRY_BONUS_POINTS : 0;
        const personalBest =
          hintsUsed === 0 && solveMs !== undefined && isPersonalBest(await getMovesByCouple(ctx, move.couple_id), userId, solveMs);
        await patchMove(ctx, move, {
          state: "solved",
          attempt_count: move.attempt_count + 1,
          ended_at: now,
          word_tag: undefined,
          solve_ms: solveMs,
          speed_bonus: speedBonus,
          first_try_bonus: firstTryBonus,
          hints_used: hintsUsed,
          personal_best: personalBest,
        });
        // The shared total gets the word points. Each partner's total follows the "against each
        // other" rules, so switching the play style later loses nothing.
        const pointsByUser = { ...game.points_by_user };
        pointsByUser[move.drawer_user_id] = (pointsByUser[move.drawer_user_id] ?? 0) + move.points;
        pointsByUser[userId] = (pointsByUser[userId] ?? 0) + move.points + speedBonus + firstTryBonus;
        await beginTurn(ctx, game, userId, { shared_points: game.shared_points + move.points, points_by_user: pointsByUser });
        await enqueueGamePush(ctx, {
          kind: "game_result",
          game_kind: game.kind,
          couple_id: game.couple_id,
          game_id: game.id,
          round_id: move.id,
          actor_user_id: userId,
          recipient_user_id: move.drawer_user_id,
          dedupe_key: `game_result:${move.id}`,
          skipIfPresent: true,
        });
        return {
          guess_id: guessId,
          correct,
          round_state: "solved" as const,
          points: move.points,
          speed_bonus: speedBonus,
          first_try_bonus: firstTryBonus,
          hints_used: hintsUsed,
          personal_best: personalBest,
          solve_ms: solveMs ?? null,
          created_at: now,
        };
      },
    );
  },
});

/** "Show me": the guesser gives up. The round counts as missed, scores nothing, and the guesser draws next. */
export const give_up_round = readerMutation("drawAndGuess:give_up_round", {
  args: { p_round_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, { kind: "give_up_round", scope: "games", request: ["give_up_round", roundId] }),
      async () => {
        const { move, game } = await requireRound(ctx, userId, roundId);
        if (move.guesser_user_id !== userId) fail("42501", "only the guesser can give up");
        if (move.state !== "drawing" && move.state !== "guessing") fail("23514", "this round is already finished");
        await patchMove(ctx, move, { state: "missed", ended_at: nowIso(), word_tag: undefined });
        await beginTurn(ctx, game, userId);
        return { round_id: move.id, round_state: "missed" as const };
      },
    );
  },
});

// --- After the round: result -------------------------------

/** A round that ended. The result screen only applies to these. */
function assertFinished(move: GameMove): void {
  if (move.state !== "solved" && move.state !== "missed") fail("23514", "the round is not finished yet");
}

/**
 * Records that the caller dismissed the finished round's result. The caller must be the drawer
 * or the guesser. It sets the caller's own field once and keeps the first time, so a second
 * device or a retry changes nothing. Result: `{ round_id, result_seen_at }`.
 */
export const mark_round_result_seen = readerMutation("drawAndGuess:mark_round_result_seen", {
  args: { p_round_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const { move } = await requireRound(ctx, userId, uuidArg(args.p_round_id));
    assertFinished(move);
    const field =
      move.drawer_user_id === userId ? "drawer_result_seen_at" : move.guesser_user_id === userId ? "guesser_result_seen_at" : null;
    if (field === null) return fail("42501", "only the drawer or the guesser can see this result");
    const seenAt = move[field] ?? nowIso();
    if (move[field] === undefined) await patchMove(ctx, move, { [field]: seenAt });
    return { round_id: move.id, result_seen_at: seenAt };
  },
});

// --- History and records ----------------------------------------------------

/**
 * The couple's finished rounds that hold a drawing, newest first by round number and strictly
 * before `p_before_round_number`. `p_limit` is capped at 50. With `p_starred_only` it returns
 * only the rounds the caller favorited (see favorites.ts). It does not read the clock.
 *
 * Result: `{ rounds, next_before_round_number }`. Pass `next_before_round_number` as the next
 * `p_before_round_number`; it is null when there are no more rounds. Each round has `id`,
 * `round_number`, `drawer_user_id`, `guesser_user_id`, `word`, `difficulty`, `points`, `state`,
 * `drawing_media_asset_id`, `solve_ms`, `speed_bonus`, `first_try_bonus`, `hints_used`,
 * `attempt_count`, `personal_best`,
 * `started_at`, and `ended_at`.
 */
export const get_draw_and_guess_history = readerQuery("drawAndGuess:get_draw_and_guess_history", {
  args: {
    p_starred_only: v.boolean(),
    p_before_round_number: v.optional(v.union(v.null(), v.number())),
    p_limit: v.number(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    if (!Number.isFinite(args.p_limit) || args.p_limit < 1) fail("23514", "limit must be 1 or more");
    const before = args.p_before_round_number ?? Number.MAX_SAFE_INTEGER;
    if (Number.isNaN(before)) fail("23514", "round number cursor must be a number");
    const limit = Math.min(Math.floor(args.p_limit), MAX_HISTORY_PAGE);

    const found: GameMove[] = [];
    let more = false;
    // Takes one round more than the limit to learn whether another page exists.
    const take = (move: GameMove | null): boolean => {
      if (!move || (move.state !== "solved" && move.state !== "missed") || move.drawing_media_asset_id === undefined) return false;
      if (found.length === limit) {
        more = true;
        return true;
      }
      found.push(move);
      return false;
    };
    if (args.p_starred_only) {
      for await (const star of favoritesByOrdinalDesc(ctx, userId, "game_round", before)) {
        if (star.couple_id !== coupleId) continue;
        if (take(await getByUuid(ctx, "game_moves", star.target_id))) break;
      }
    } else {
      const game = await getGame(ctx, coupleId, "draw_and_guess");
      const moves = game
        ? ctx.db
            .query("game_moves")
            .withIndex("by_game_id_round_number", (q) => q.eq("game_id", game.id).lt("round_number", before))
            .order("desc")
        : null;
      if (moves) {
        for await (const move of moves) {
          if (take(move)) break;
        }
      }
    }

    const rounds = [];
    for (const move of found) rounds.push(await historyRoundJson(ctx, move));
    return { rounds, next_before_round_number: more ? found[found.length - 1].round_number : null };
  },
});

/**
 * One finished round by id, in the shape of the rounds of `get_draw_and_guess_history`. The phone
 * uses it to open a saved or searched drawing that is not in a loaded page. Null when the couple
 * has no such finished round.
 */
export const get_draw_and_guess_history_round = readerQuery("drawAndGuess:get_draw_and_guess_history_round", {
  args: { p_round_id: v.string() },
  handler: readDrawAndGuessHistoryRound,
});

export async function readDrawAndGuessHistoryRound(ctx: ReaderCtx, args: { p_round_id: string }) {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const move = await getByUuid(ctx, "game_moves", uuidArg(args.p_round_id));
  if (!move || move.couple_id !== coupleId) return null;
  if ((move.state !== "solved" && move.state !== "missed") || move.drawing_media_asset_id === undefined) return null;
  return await historyRoundJson(ctx, move);
}

async function historyRoundJson(ctx: ReaderCtx, move: GameMove) {
  const guesses = await listGuesses(ctx, move.id);
  return {
    id: move.id,
    round_number: move.round_number,
    drawer_user_id: move.drawer_user_id,
    guesser_user_id: move.guesser_user_id,
    ...roundWordJson(move),
    difficulty: move.difficulty,
    points: move.points,
    state: move.state,
    drawing_media_asset_id: move.drawing_media_asset_id!,
    drawing_accessibility_text: await gameDrawingDescription(ctx, move.drawing_media_asset_id),
    ...roundOutcomeJson(move),
    attempt_count: move.attempt_count,
    guesses: isSealedRound(move) ? [] : guesses.map((guess) => guess.text ?? ""),
    // A sealed round's guesses, oldest first, for the phone to open as `guesses`.
    ...(isSealedRound(move)
      ? { sealed_guesses: guesses.map((guess) => ({ id: guess.id, ...guessTextJson(guess) })) }
      : {}),
    started_at: move.started_at,
    ended_at: move.ended_at ?? null,
  };
}

/**
 * Each partner's numbers, the caller first. It scans the couple's rounds, which is fine for one
 * couple. `solves` counts rounds they solved as the guesser. `first_try_solves` counts the solves
 * that earned the first-try bonus. `average_solve_ms` covers hint-free solves of 10 minutes or
 * less, and `fastest_solve_ms` with `fastest_solve_word` covers every hint-free solve. Both are
 * null with none. `drawings_solved` counts rounds they drew that the partner solved.
 *
 * Result: `{ partners: [{ user_id, solves, first_try_solves, average_solve_ms, fastest_solve_ms,
 * fastest_solve_word, drawings_solved }] }`.
 */
export const get_draw_and_guess_records = readerQuery("drawAndGuess:get_draw_and_guess_records", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const members = await listActiveMembers(ctx, coupleId);
    const ids = [userId, ...members.map((member) => member.user_id).filter((id) => id !== userId)];
    const moves = await getMovesByCouple(ctx, coupleId);
    return { partners: ids.map((id) => playerRecords(moves, id)) };
  },
});
