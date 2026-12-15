import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { mutation } from "./lib/functions";
import { getCurrentEntitledCoupleId } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { encryptionRequired, refuseEncryption } from "./lib/encryption";
import { fail } from "./lib/errors";
import { dataEpoch, enqueueGamePush, requireGameSettings, requirePartnerId } from "./lib/games";
import { newUuid, uuidArg } from "./lib/ids";
import {
  applyPiccanteAction, getPiccanteGame, hasLegacySecrets, latestUnseenPiccanteResult, newPiccanteState, piccanteSealedHide,
  piccanteTurnToken, piccanteView, preservePiccanteRound, type PiccanteAction, type PiccanteGame, type PiccanteState,
} from "./lib/piccante";
import { requireSealedHide, settlePiccanteBite } from "./lib/piccanteProtection";
import { applyCoupleActivity } from "./lib/streaks";
import { nowIso } from "./lib/time";

/** An encrypted account never reads a legacy round's tiles or notes. `ensure_piccante_game` restarts that round. */
const readable = (state: PiccanteState, encrypted: boolean) => !encrypted || !hasLegacySecrets(state);

async function envelope(ctx: ReaderCtx, coupleId: string, userId: string) {
  const game = await getPiccanteGame(ctx, coupleId);
  const result = await latestUnseenPiccanteResult(ctx, coupleId, userId);
  const encrypted = await encryptionRequired(ctx, userId);
  const partnerId = game ? userId === game.state.starter_user_id ? game.state.partner_user_id : game.state.starter_user_id : await requirePartnerId(ctx, coupleId, userId);
  return { user_id: userId, couple_id: coupleId, partner_user_id: partnerId, data_epoch: dataEpoch(),
    game: game && readable(game.state, encrypted) ? piccanteView(game.state, game, userId) : null,
    unseen_result: result && game && readable(result.state, encrypted) ? piccanteView(result.state, game, userId) : null };
}
// A mutation gives each request a fresh clock sample instead of a cached query value.
export const sample_piccante_clock = mutation({ args: {}, handler: async ctx => {
  const userId = await requireUserId(ctx);
  await getCurrentEntitledCoupleId(ctx, userId);
  return nowIso();
} });
export const get_piccante = readerQuery("piccante:get_piccante", { args: {}, handler: async ctx => {
  const userId = await requireUserId(ctx);
  return envelope(ctx, await getCurrentEntitledCoupleId(ctx, userId), userId);
} });
export const ensure_piccante_game = readerMutation("piccante:ensure_piccante_game", { args: {}, handler: async ctx => {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  await assertNoPendingAccountDeletion(ctx, userId);
  const encrypted = await encryptionRequired(ctx, userId);
  const existing = await getPiccanteGame(ctx, coupleId);
  if (!existing) {
    const partnerId = await requirePartnerId(ctx, coupleId, userId);
    await requireGameSettings(ctx, coupleId);
    const now = nowIso();
    await ctx.db.insert("piccante_games", { id: newUuid(), couple_id: coupleId, version: 1,
      state: newPiccanteState(userId, partnerId, 1, now, encrypted), wins_by_user: {}, games_finished: 0,
      turn_started_at: now, created_at: now, updated_at: now });
  } else if (!readable(existing.state, encrypted) && existing.state.phase !== "finished") {
    // A round begun before enrollment holds plaintext. Start the next one and keep the scores.
    const now = nowIso();
    const { starter_user_id: starter, partner_user_id: partner, game_number: number } = existing.state;
    await preservePiccanteRound(ctx, existing, now);
    await ctx.db.patch(existing._id, { state: newPiccanteState(starter, partner, number + 1, now, true),
      version: existing.version + 1, turn_started_at: now, turn_reminder_sent_at: undefined, updated_at: now });
  }
  return envelope(ctx, coupleId, userId);
} });
const moveArgs = { p_game_id: v.string(), p_expected_version: v.number(), ...clientOperationArgs };
type MoveArgs = { p_game_id: string; p_expected_version: number; p_client_operation_id: string; p_client_id: string; p_client_sequence: number; p_local_created_at: string };

/** The round an encrypted move applies to. A round with nothing hidden yet becomes encrypted. */
function roundFor(state: PiccanteState, encrypted: boolean, action: PiccanteAction): PiccanteState {
  if (state.sealed) return encrypted ? state : refuseEncryption();
  if (!encrypted) return state;
  if (!hasLegacySecrets(state) || (state.phase === "finished" && action.kind === "rematch")) return { ...state, sealed: true };
  return refuseEncryption();
}

async function move(ctx: WriterCtx, args: MoveArgs, action: PiccanteAction) {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const gameId = uuidArg(args.p_game_id);
  const existing = await getPiccanteGame(ctx, coupleId);
  if (!existing || existing.id !== gameId) return fail("42501", "active entitled game access is required");
  const encrypted = await encryptionRequired(ctx, userId);
  if (encrypted && action.kind === "hide") return refuseEncryption();
  if (action.kind === "hide_sealed") {
    // Authenticated before deduplication, so a replay from a revoked device is refused too.
    if (!encrypted || !existing.state.sealed || !existing.state.size) return refuseEncryption();
    await requireSealedHide(ctx, { userId, coupleId, gameId, gameNumber: existing.state.game_number, size: existing.state.size,
      operationId: uuidArg(args.p_client_operation_id), hide: action.sealed });
  }
  // A stored response outlives the game for 30 days, and the view can hold the partner's chili note.
  await runClientOperation(ctx, userId, toClientOperation(args, { kind: `piccante_${action.kind === "hide_sealed" ? "hide" : action.kind}`, scope: "games", request: [gameId, args.p_expected_version, action] }), async () => {
    const game = await getPiccanteGame(ctx, coupleId);
    if (!game || game.version !== args.p_expected_version) return fail("40001", "the game has changed");
    const now = nowIso();
    const state = applyPiccanteAction(roundFor(game.state, encrypted, action), userId, action, now);
    if (action.kind === "rematch") {
      const result = await preservePiccanteRound(ctx, game, now);
      if (result && !result.seen_by_user_ids.includes(userId)) await ctx.db.patch(result._id, { seen_by_user_ids: [...result.seen_by_user_ids, userId] });
    }
    await commit(ctx, game, state, userId, action.kind, now);
    if (action.kind === "hide" || action.kind === "hide_sealed" || action.kind === "bite") await applyCoupleActivity(ctx, {
      couple_id: coupleId, user_id: userId, couple_day_id: await getOrCreateCoupleDayAt(ctx, coupleId, now),
      activity_kind: "game_turn_completed", occurred_at: now,
      dedupe_key: `piccante:${gameId}:${state.game_number}:${action.kind === "bite" ? "bite" : "hide"}:${state.bites.length + (state.pending_bite ? 1 : 0)}:${userId}`,
      metadata: { game_id: gameId, kind: "piccante" } });
    return null;
  });
  return envelope(ctx, coupleId, userId);
}

/** Saves a new state with its scores, result row and push. `actor` made the move the state settles. */
async function commit(ctx: WriterCtx, game: PiccanteGame, state: PiccanteState, actor: string, kind: PiccanteAction["kind"], now: string) {
  const finished = state.phase === "finished";
  const wins = { ...game.wins_by_user };
  if (finished && state.winner_user_id) wins[state.winner_user_id] = (wins[state.winner_user_id] ?? 0) + 1;
  // A bite waits for the phone to open the tile. Give an interrupted bite
  // its own 72-hour reminder, without announcing a turn or result yet.
  const turnMoved = kind !== "sniff" && !state.pending_bite;
  await ctx.db.patch(game._id, { state, wins_by_user: wins, games_finished: game.games_finished + (finished ? 1 : 0),
    version: game.version + 1, updated_at: now,
    ...(kind !== "sniff" ? { turn_started_at: now, turn_reminder_sent_at: undefined } : {}) });
  const resultId = finished ? newUuid() : undefined;
  if (resultId) await ctx.db.insert("piccante_results", { id: resultId, game_id: game.id, couple_id: game.couple_id,
    game_number: state.game_number, state, finished_at: now, seen_by_user_ids: [] });
  const recipient = finished ? state.winner_user_id : state.turn_user_id;
  if (recipient && recipient !== actor && turnMoved) {
    const token = resultId ?? piccanteTurnToken({ ...game, state });
    await enqueueGamePush(ctx, { kind: finished ? "game_result" : "game_turn_ready", game_kind: "piccante", couple_id: game.couple_id,
      game_id: game.id, round_id: token, actor_user_id: actor, recipient_user_id: recipient,
      dedupe_key: `piccante:${game.id}:${token}`, skipIfPresent: true });
  }
}
export const choose_piccante_size = readerMutation("piccante:choose_piccante_size", { args: { ...moveArgs, p_size: v.number() }, handler: (ctx, args) => move(ctx, args, { kind: "size", size: args.p_size }) });
export const hide_piccante_chili = readerMutation("piccante:hide_piccante_chili", { args: { ...moveArgs, p_tile: v.optional(v.number()), p_note: v.optional(v.union(v.string(), v.null())),
  /** An encrypted hide replaces `p_tile` and `p_note`. Its round number and size are checked against the game. */
  p_sealed_hide: v.optional(piccanteSealedHide), p_game_number: v.optional(v.number()), p_size: v.optional(v.number()) }, handler: async (ctx, args) => {
  if (args.p_sealed_hide) {
    if (args.p_tile !== undefined || args.p_note != null) return refuseEncryption();
    const userId = await requireUserId(ctx);
    const game = await getPiccanteGame(ctx, await getCurrentEntitledCoupleId(ctx, userId));
    if (game && ((args.p_game_number ?? game.state.game_number) !== game.state.game_number || (args.p_size ?? game.state.size) !== game.state.size)) return fail("40001", "the game has changed");
    return move(ctx, args, { kind: "hide_sealed", sealed: args.p_sealed_hide });
  }
  if (args.p_tile === undefined) return fail("23514", "that move is not allowed");
  return move(ctx, args, { kind: "hide", tile: args.p_tile, ...(args.p_note ? { note: args.p_note } : {}) });
} });
/** Settles an encrypted bite with each hider's opening for that tile. Either partner's phone may send it, and a repeat is harmless. */
export const resolve_piccante_bite = readerMutation("piccante:resolve_piccante_bite", { args: { p_game_id: v.string(), p_tile: v.number(),
  p_openings: v.array(v.object({ p_user_id: v.string(), p_chili: v.boolean(), p_salt: v.string() })) }, handler: async (ctx, args) => {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const game = await getPiccanteGame(ctx, coupleId);
  if (!game || game.id !== uuidArg(args.p_game_id)) return fail("42501", "active entitled game access is required");
  if (!await encryptionRequired(ctx, userId) || !game.state.sealed) return refuseEncryption();
  const pending = game.state.pending_bite;
  if (!pending) return envelope(ctx, coupleId, userId);
  if (pending.tile !== args.p_tile) return fail("40001", "the game has changed");
  const chili = await settlePiccanteBite(game.state, game.id, pending.tile,
    args.p_openings.map(o => ({ user_id: uuidArg(o.p_user_id), chili: o.p_chili, salt: o.p_salt })));
  const now = nowIso();
  const state = applyPiccanteAction(game.state, userId, { kind: "resolve", tile: pending.tile, chili }, now);
  await commit(ctx, game, state, pending.user_id, "resolve", now);
  return envelope(ctx, coupleId, userId);
} });
export const bite_piccante_chocolate = readerMutation("piccante:bite_piccante_chocolate", { args: { ...moveArgs, p_tile: v.number() }, handler: (ctx, args) => move(ctx, args, { kind: "bite", tile: args.p_tile }) });
export const sniff_piccante_chocolate = readerMutation("piccante:sniff_piccante_chocolate", { args: { ...moveArgs, p_tile: v.number() }, handler: (ctx, args) => move(ctx, args, { kind: "sniff", tile: args.p_tile }) });
export const start_piccante_rematch = readerMutation("piccante:start_piccante_rematch", { args: moveArgs, handler: (ctx, args) => move(ctx, args, { kind: "rematch" }) });
export const mark_piccante_result_seen = readerMutation("piccante:mark_piccante_result_seen", { args: { p_game_id: v.string(), p_game_number: v.number(), ...clientOperationArgs }, handler: async (ctx, args) => {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const game = await getPiccanteGame(ctx, coupleId);
  if (!game || game.id !== uuidArg(args.p_game_id)) return fail("42501", "active entitled game access is required");
  await runClientOperation(ctx, userId, toClientOperation(args, { kind: "piccante_seen", scope: "games", request: [game.id, args.p_game_number] }), async () => {
    const result = await ctx.db.query("piccante_results").withIndex("by_couple_id_game_number", q => q.eq("couple_id", coupleId).eq("game_number", args.p_game_number)).unique();
    if (!result) return fail("23514", "the game has not finished");
    if (!result.seen_by_user_ids.includes(userId)) {
      await ctx.db.patch(result._id, { seen_by_user_ids: [...result.seen_by_user_ids, userId] });
    }
    return null;
  });
  return envelope(ctx, coupleId, userId);
} });
export const get_piccante_result = readerQuery("piccante:get_piccante_result", {
  args: { p_game_number: v.number() },
  handler: readPiccanteResult,
});

export async function readPiccanteResult(ctx: ReaderCtx, args: { p_game_number: number }) {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const game = await getPiccanteGame(ctx, coupleId);
  const result = await ctx.db.query("piccante_results").withIndex("by_couple_id_game_number", q => q.eq("couple_id", coupleId).eq("game_number", args.p_game_number)).unique();
  if (!result || !game || !readable(result.state, await encryptionRequired(ctx, userId))) return null;
  return piccanteView(result.state, game, userId, result.seen_by_user_ids.includes(userId));
}
