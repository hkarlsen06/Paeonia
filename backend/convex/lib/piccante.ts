import { defineTable } from "convex/server";
import { v, type Infer } from "convex/values";
import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { currentEncryptionEpoch } from "./encryption";
import { fail } from "./errors";
import type { GameBackend } from "./gameRegistry";
import { enqueueGamePush, remindEachTurn, TURN_REMINDER_AFTER_MS, type GameWait } from "./games";
import { newUuid } from "./ids";
import { addMs } from "./time";

/** An encrypted hide. Neither the server nor the partner can tell which commitment is the chili.
 * The phone verifies each opened tile against its commitment before settling the bite. */
export const piccanteSealedHide = v.object({
  /** The hide's client operation id, the revision of every envelope below. */
  revision: v.string(),
  /** One SHA-256 commitment per tile, in tile order. */
  commitments: v.array(v.string()),
  /** One gated opening per tile. The server releases a tile's opening only once it is bitten or sniffed. */
  openings: v.array(v.string()),
  /** The hider's own tile, gated until the result. */
  chili: v.string(),
  /** The note, always present and padded, so its absence and length stay private. */
  note: v.string(),
});
export const piccanteState = v.object({
  game_number: v.number(), starter_user_id: v.string(), partner_user_id: v.string(),
  turn_user_id: v.optional(v.string()), phase: v.union(v.literal("choosing"), v.literal("hiding"), v.literal("biting"), v.literal("finished")),
  size: v.optional(v.number()),
  /** Set when the round started for an encrypted couple. Legacy and encrypted moves never mix in one round. */
  sealed: v.optional(v.boolean()),
  chilis: v.array(v.object({ tile: v.optional(v.number()), user_id: v.string(), note: v.optional(v.string()), sealed: v.optional(piccanteSealedHide) })),
  sniffs: v.array(v.object({ tile: v.number(), user_id: v.string(), has_chili: v.optional(v.boolean()) })),
  bites: v.array(v.object({ tile: v.number(), user_id: v.string(), play_at: v.string() })),
  /** An encrypted bite waits here until a phone opens both tile commitments. */
  pending_bite: v.optional(v.object({ tile: v.number(), user_id: v.string(), bitten_at: v.string() })),
  winner_user_id: v.optional(v.string()), loser_user_id: v.optional(v.string()),
  started_at: v.string(), finished_at: v.optional(v.string()),
});
export const piccanteTables = {
  piccante_games: defineTable({ id: v.string(), couple_id: v.string(), version: v.number(), state: piccanteState,
    wins_by_user: v.record(v.string(), v.number()), games_finished: v.number(), turn_started_at: v.string(),
    turn_reminder_sent_at: v.optional(v.string()), created_at: v.string(), updated_at: v.string(),
  }).index("by_uuid", ["id"]).index("by_couple_id", ["couple_id"])
    .index("by_turn_reminder_sent_at_turn_started_at", ["turn_reminder_sent_at", "turn_started_at"]),
  // Unfinished rounds have no result. Only their authors can import and export the individual choices.
  piccante_retired_hides: defineTable({
    id: v.string(), game_id: v.string(), couple_id: v.string(), game_number: v.number(),
    user_id: v.string(), size: v.number(), retired_at: v.string(),
    tile: v.optional(v.number()), note: v.optional(v.string()), revision: v.optional(v.string()),
    sealed_choice: v.optional(v.string()), sealed_chili: v.optional(v.string()), sealed_note: v.optional(v.string()),
  }).index("by_couple_id_user_id", ["couple_id", "user_id"]),
  piccante_results: defineTable({ id: v.string(), game_id: v.string(), couple_id: v.string(), game_number: v.number(), state: piccanteState,
    seen_by_user_ids: v.array(v.string()), finished_at: v.string(),
  }).index("by_uuid", ["id"]).index("by_couple_id", ["couple_id"])
    .index("by_couple_id_game_number", ["couple_id", "game_number"])
    .index("by_couple_id_finished_at_game_number", ["couple_id", "finished_at", "game_number"]),
};
export type PiccanteState = Infer<typeof piccanteState>;
export type PiccanteGame = Doc<"piccante_games">;
export type PiccanteSealedHide = Infer<typeof piccanteSealedHide>;
export type PiccanteAction = { kind: "size"; size: number } | { kind: "hide"; tile: number; note?: string } |
  { kind: "hide_sealed"; sealed: PiccanteSealedHide } | { kind: "bite"; tile: number } | { kind: "sniff"; tile: number } |
  { kind: "resolve"; tile: number; chili: boolean } | { kind: "rematch" };

export function newPiccanteState(starter: string, partner: string, number: number, now: string, sealed = false): PiccanteState {
  return { game_number: number, starter_user_id: starter, partner_user_id: partner,
    phase: "choosing", chilis: [], sniffs: [], bites: [], started_at: now, ...(sealed ? { sealed: true } : {}) };
}

/** A legacy round that already holds a hidden choice can't continue on an encrypted account. */
export function hasLegacySecrets(state: PiccanteState): boolean {
  return !state.sealed && (state.chilis.length > 0 || state.sniffs.length > 0);
}

/** Applies one legal action without mutating the previous state. Hidden information stays here.
 * An encrypted round only checks shape: the hider's device proves each bitten tile with its opening. */
export function applyPiccanteAction(state: PiccanteState, userId: string, action: PiccanteAction, now: string): PiccanteState {
  if (userId !== state.starter_user_id && userId !== state.partner_user_id) return fail("42501", "active entitled game access is required");
  const sealed = state.sealed === true;
  if (action.kind === "rematch") {
    if (state.phase !== "finished") return fail("23514", "that move is not allowed");
    return newPiccanteState(state.partner_user_id, state.starter_user_id, state.game_number + 1, now, sealed);
  }
  if (action.kind === "size") {
    if (state.phase !== "choosing" || ![3, 4, 5].includes(action.size)) return fail("23514", "that move is not allowed");
    const partner = userId === state.starter_user_id ? state.partner_user_id : state.starter_user_id;
    return { ...state, starter_user_id: userId, partner_user_id: partner,
      turn_user_id: userId, size: action.size, phase: "hiding" };
  }
  const other = userId === state.starter_user_id ? state.partner_user_id : state.starter_user_id;
  if (action.kind === "resolve") {
    // Either phone may resolve, so this is checked against the pending bite, not the turn.
    const pending = state.pending_bite;
    if (!sealed || !pending || pending.tile !== action.tile) return fail("40001", "the game has changed");
    const biter = pending.user_id;
    const rest = biter === state.starter_user_id ? state.partner_user_id : state.starter_user_id;
    const bites = [...state.bites, { tile: pending.tile, user_id: biter, play_at: addMs(now, 900) }];
    const base = { ...state, bites, pending_bite: undefined };
    if (action.chili) return { ...base, phase: "finished", turn_user_id: undefined, winner_user_id: rest, loser_user_id: biter, finished_at: now };
    return { ...base, turn_user_id: rest };
  }
  if (state.turn_user_id !== userId || state.pending_bite) return fail("42501", "it is not your turn");
  if (action.kind === "hide_sealed") {
    if (!sealed || state.phase !== "hiding" || !state.size || state.chilis.some(c => c.user_id === userId)) return fail("23514", "that move is not allowed");
    const cells = state.size * state.size;
    if (action.sealed.commitments.length !== cells || action.sealed.openings.length !== cells) return fail("23514", "that move is not allowed");
    const chilis = [...state.chilis, { user_id: userId, sealed: action.sealed }];
    return { ...state, chilis, phase: chilis.length === 2 ? "biting" : "hiding", turn_user_id: chilis.length === 2 ? userId : other };
  }
  const tile = action.tile;
  if (!state.size || !Number.isInteger(tile) || tile < 0 || tile >= state.size * state.size || state.bites.some(b => b.tile === tile)) return fail("23514", "that move is not allowed");
  if (action.kind === "hide") {
    if (sealed || state.phase !== "hiding" || state.chilis.some(c => c.user_id === userId)) return fail("23514", "that move is not allowed");
    const note = action.note?.trim() || undefined;
    if (note && ([...note].length > 60 || /[\p{Cc}\p{Zl}\p{Zp}]/u.test(note))) return fail("23514", "note must be one line of 1 to 60 characters");
    const chilis = [...state.chilis, { tile, user_id: userId, ...(note ? { note } : {}) }];
    return { ...state, chilis, phase: chilis.length === 2 ? "biting" : "hiding", turn_user_id: chilis.length === 2 ? userId : other };
  }
  if (state.phase !== "biting") return fail("23514", "that move is not allowed");
  if (action.kind === "sniff") {
    if (state.sniffs.some(s => s.user_id === userId)) return fail("23514", "that move is not allowed");
    // The sniffer's phone refuses its own chili. The server can't see which tile that is.
    if (sealed) return { ...state, sniffs: [...state.sniffs, { tile, user_id: userId }] };
    if (state.chilis.some(c => c.user_id === userId && c.tile === tile)) return fail("23514", "that move is not allowed");
    return { ...state, sniffs: [...state.sniffs, { tile, user_id: userId, has_chili: state.chilis.some(c => c.tile === tile) }] };
  }
  if (sealed) return { ...state, pending_bite: { tile, user_id: userId, bitten_at: now } };
  const bites = [...state.bites, { tile, user_id: userId, play_at: addMs(now, 900) }];
  if (state.chilis.some(c => c.tile === tile)) return { ...state, bites, phase: "finished", turn_user_id: undefined, winner_user_id: other, loser_user_id: userId, finished_at: now };
  return { ...state, bites, turn_user_id: other };
}

export function piccanteView(state: PiccanteState, game: Pick<PiccanteGame, "id" | "version" | "wins_by_user" | "games_finished">, userId: string, revealResult = true) {
  const hiddenResult = state.phase === "finished" && !revealResult;
  const phase: PiccanteState["phase"] = hiddenResult ? "biting" : state.phase;
  const sealed = state.sealed === true;
  const mine = hiddenResult || sealed ? undefined : state.chilis.find(c => c.user_id === userId);
  const sniff = hiddenResult || sealed ? undefined : state.sniffs.find(s => s.user_id === userId);
  const partner = state.starter_user_id === userId ? state.partner_user_id : state.starter_user_id;
  const bites = hiddenResult ? state.bites.slice(0, -1) : state.bites;
  const turn = state.phase === "choosing" || state.pending_bite ? null : state.turn_user_id ?? null;
  return { id: game.id, game_number: state.game_number, version: game.version, starter_user_id: state.starter_user_id,
    turn_user_id: turn, phase, size: state.size ?? null, my_chili: mine?.tile ?? null,
    my_note: mine?.note ?? null, partner_hidden: state.chilis.some(c => c.user_id !== userId),
    my_sniff: sniff ? { tile: sniff.tile, has_chili: sniff.has_chili ?? false } : null,
    bites,
    chilis: !sealed && state.phase === "finished" && revealResult ? state.chilis.map(c => ({ tile: c.tile!, user_id: c.user_id, note: c.note ?? null })) : [],
    winner_user_id: hiddenResult ? null : state.winner_user_id ?? null, loser_user_id: hiddenResult ? null : state.loser_user_id ?? null,
    my_wins: game.wins_by_user[userId] ?? 0, partner_wins: game.wins_by_user[partner] ?? 0,
    games_finished: game.games_finished, started_at: state.started_at, finished_at: state.finished_at ?? null,
    ...(sealed ? { sealed: sealedView(state, userId, bites, hiddenResult) } : {}) };
}

/**
 * What an encrypted round hands this phone. The phone opens its own hide at any time, both hiders'
 * openings for each bitten or pending tile, the partner's opening for its own sniff, and both
 * chilis and notes after a revealed result. Nothing else of the partner's hide leaves the server.
 */
function sealedView(state: PiccanteState, userId: string, bites: PiccanteState["bites"], hiddenResult: boolean) {
  const hides = state.chilis.flatMap(c => c.sealed ? [{ user_id: c.user_id, hide: c.sealed }] : []);
  const pending = hiddenResult ? undefined : state.pending_bite;
  const tiles = new Set([...bites.map(b => b.tile), ...(pending ? [pending.tile] : [])]);
  const openings = hides.flatMap(({ user_id, hide }) => [...tiles].sort((x, y) => x - y)
    .map(tile => ({ user_id, tile, value: hide.openings[tile] })));
  const own = hiddenResult ? undefined : hides.find(h => h.user_id === userId)?.hide;
  const sniff = hiddenResult ? undefined : state.sniffs.find(s => s.user_id === userId);
  const sniffed = sniff && hides.find(h => h.user_id !== userId);
  const revealed = !hiddenResult && state.phase === "finished";
  return {
    hiders: hides.map(({ user_id, hide }) => ({ user_id, revision: hide.revision, commitments: hide.commitments })),
    mine: own ? { chili: own.chili, note: own.note } : null,
    openings,
    sniff: sniff && sniffed ? { tile: sniff.tile, user_id: sniffed.user_id, value: sniffed.hide.openings[sniff.tile] } : null,
    pending_bite: pending ? { tile: pending.tile, user_id: pending.user_id } : null,
    results: revealed ? hides.map(({ user_id, hide }) => ({ user_id, chili: hide.chili, note: hide.note })) : [],
  };
}
/** Runs in the transaction that advances the game number. Never turn an unfinished hide into a result. */
export async function preservePiccanteRound(ctx: WriterCtx, game: PiccanteGame, now: string) {
  const { state, id: game_id, couple_id } = game;
  const { game_number, size, finished_at } = state;
  if (state.phase === "finished") {
    const result = await ctx.db.query("piccante_results").withIndex("by_couple_id_game_number",
      q => q.eq("couple_id", couple_id).eq("game_number", game_number)).unique();
    if (result) return result;
    if (!finished_at) return fail("23514", "finished game has no end time");
    await ctx.db.insert("piccante_results", {
      id: newUuid(), game_id, couple_id, game_number, state, finished_at,
      seen_by_user_ids: [state.starter_user_id, state.partner_user_id],
    });
    return null;
  }
  for (const { user_id, tile, note, sealed } of state.chilis) {
    if (!size || (user_id !== state.starter_user_id && user_id !== state.partner_user_id)) {
      return fail("23514", "invalid interrupted hide");
    }
    const content = sealed
      ? { sealed_chili: sealed.chili, sealed_note: sealed.note, revision: sealed.revision }
      : { tile, note };
    await ctx.db.insert("piccante_retired_hides", {
      id: newUuid(), game_id, couple_id, user_id, game_number, size, retired_at: now, ...content,
    });
  }
  return null;
}

export const getPiccanteGame = (ctx: ReaderCtx, coupleId: string) => ctx.db.query("piccante_games").withIndex("by_couple_id", q => q.eq("couple_id", coupleId)).unique();
export async function latestUnseenPiccanteResult(ctx: ReaderCtx, coupleId: string, userId: string) {
  const latest = await ctx.db.query("piccante_results").withIndex("by_couple_id_game_number", q => q.eq("couple_id", coupleId)).order("desc").first();
  return latest && !latest.seen_by_user_ids.includes(userId) ? latest : null;
}
// A pending bite has not moved the turn or added a bite yet. A distinct token
// cancels any previous reminder without putting the tile in the notification.
const turnToken = (game: PiccanteGame) => game.state.pending_bite
  ? `${game.state.game_number}:${game.version}`
  : `${game.state.game_number}:${game.state.chilis.length}:${game.state.bites.length}:${game.state.phase}`;
export { turnToken as piccanteTurnToken };

/** The biter can finish on their next read only while their current archive
 * has an approved phone and the couple still has an accepted key agreement. */
async function canFinishBite(ctx: ReaderCtx, game: PiccanteGame, recipient: string) {
  const { state } = game;
  const pending = state.pending_bite;
  if (!pending || !state.sealed || state.phase !== "biting" || pending.user_id !== recipient ||
      state.turn_user_id !== recipient || state.chilis.length !== 2 ||
      !state.chilis.every(hide => hide.sealed?.openings[pending.tile] && hide.sealed.commitments[pending.tile])) {
    return false;
  }
  const epoch = await currentEncryptionEpoch(ctx, game.couple_id);
  if (!epoch?.accepted_by) return false;
  const archive = epoch.creator_id === recipient ? epoch.creator_archive_id : epoch.partner_archive_id;
  const phone = await ctx.db.query("encryption_devices")
    .withIndex("by_archive_id", q => q.eq("archive_id", archive))
    .filter(q => q.and(q.eq(q.field("user_id"), recipient), q.eq(q.field("revoked_at"), undefined))).first();
  return phone !== null;
}

export const piccanteBackend: GameBackend = {
  async waitingFor(ctx, coupleId, userId): Promise<GameWait[]> {
    const game = await getPiccanteGame(ctx, coupleId);
    if (!game) return [];
    if (game.state.phase !== "choosing" && !game.state.pending_bite && game.state.turn_user_id === userId) return [{ kind: "piccante", key: `turn:${game.id}:${turnToken(game)}` }];
    const result = await latestUnseenPiccanteResult(ctx, coupleId, userId);
    return result ? [{ kind: "piccante", key: `result:${result.id}` }] : [];
  },
  async pushStillWanted(ctx, push, payload, recipient) {
    if (typeof payload.couple_id !== "string") return false;
    const game = await getPiccanteGame(ctx, payload.couple_id);
    if (!game) return false;
    if (push === "game_result") {
      const result = await latestUnseenPiccanteResult(ctx, game.couple_id, recipient);
      // Previously queued results identified the game by number.
      return result !== null && (result.id === payload.round_id || String(result.game_number) === payload.round_id);
    }
    if (payload.round_id !== turnToken(game)) return false;
    if (game.state.pending_bite) {
      return push === "game_turn_reminder" && payload.game_id === game.id && await canFinishBite(ctx, game, recipient);
    }
    return game.state.phase !== "choosing" && game.state.turn_user_id === recipient;
  },
  coupleRows: [
    (ctx, coupleId) => ctx.db.query("piccante_retired_hides").withIndex("by_couple_id_user_id", q => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("piccante_games").withIndex("by_couple_id", q => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("piccante_results").withIndex("by_couple_id", q => q.eq("couple_id", coupleId)),
  ],
  async sendDueTurnReminders(ctx: WriterCtx, now, limit) {
    const games = await ctx.db.query("piccante_games").withIndex("by_turn_reminder_sent_at_turn_started_at", q => q.eq("turn_reminder_sent_at", undefined).lte("turn_started_at", addMs(now, -TURN_REMINDER_AFTER_MS))).take(limit);
    const sent = await remindEachTurn("piccante", games, async (game) => {
      await ctx.db.patch(game._id, { turn_reminder_sent_at: now });
      const recipient = game.state.pending_bite?.user_id ?? game.state.turn_user_id;
      if (game.state.phase === "choosing" || !recipient || !await canAccessCoupleContent(ctx, recipient, game.couple_id)) return 0;
      if (game.state.pending_bite && !await canFinishBite(ctx, game, recipient)) return 0;
      const actor = recipient === game.state.starter_user_id ? game.state.partner_user_id : game.state.starter_user_id;
      return await enqueueGamePush(ctx, { kind: "game_turn_reminder", game_kind: "piccante", couple_id: game.couple_id, game_id: game.id,
        round_id: turnToken(game), actor_user_id: actor, recipient_user_id: recipient, dedupe_key: `piccante:reminder:${game.id}:${turnToken(game)}` });
    });
    return { sent, checked: games.length };
  },
};
