import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import type { ReaderCtx } from "./lib/db";
import { getByUuid, requireByUuid } from "./lib/db";
import { encryptionRequired, refuseEncryption, requireSealed } from "./lib/encryption";
import { fail, uniqueViolation } from "./lib/errors";
import { favoritesByOrdinalDesc } from "./lib/favoriteRows";
import {
  assertCorpseAssetUsable,
  corpseGameJson,
  dealIdeas,
  deckSeed,
  drewFeet,
  figureJson,
  findIdea,
  getCorpseGame,
  hasStrip,
  ideaCatalog,
  isPartIndex,
  MAX_HISTORY_PAGE,
  patchCorpseGame,
  progressAfter,
  RECENT_FIGURES,
  requireProtectedParts,
  revealSeenAt,
  turnPushPart,
  type CorpseFigure,
  type CorpseGame,
} from "./lib/exquisiteCorpse";
import { dataEpoch, enqueueGamePush, getGameSettings, requireCoupleAccess, requireGameSettings, requirePartnerId } from "./lib/games";
import { newUuid, optionalUuidArg, uuidArg } from "./lib/ids";
import { applyCoupleActivity } from "./lib/streaks";
import { requireGameTitle } from "./lib/text";
import { nowIso } from "./lib/time";

// Exquisite corpse functions. The rules and decisions are in docs/games/exquisite-corpse.md.
// Helpers and json shapes are in lib/exquisiteCorpse.ts. Settings, invites, presence, and the relay
// ticket are shared by all games and live in games.ts.

const nullableString = v.optional(v.union(v.null(), v.string()));

// --- Shared lookups ---------------------------------------------------------

/** The game by id, for a caller who may access its couple. Fails with 42501 otherwise. */
async function requireGame(ctx: ReaderCtx, userId: string, gameId: string): Promise<CorpseGame> {
  const game = await getByUuid(ctx, "exquisite_corpse_games", gameId);
  if (!game) return fail("42501", "active entitled game access is required");
  await requireCoupleAccess(ctx, userId, game.couple_id);
  return game;
}

/** The finished figure by id, for a caller who may access its couple. 42501 when missing, 23514 while it is still in progress. */
async function requireFinishedFigure(ctx: ReaderCtx, userId: string, figureId: string): Promise<CorpseFigure> {
  const figure = await getByUuid(ctx, "exquisite_corpse_figures", figureId);
  if (!figure) return fail("42501", "active entitled game access is required");
  await requireCoupleAccess(ctx, userId, figure.couple_id);
  if (figure.finished_at === undefined) return fail("23514", "the creature is not finished yet");
  return figure;
}

// --- The game and its screen -------------------------------------------------

/**
 * Gets or creates the couple's Exquisite corpse game. The caller starts: figure 1, the head, their
 * turn. Needs a partner and the game settings, so the app runs setup before this.
 * Result: `{ game_id, created }`.
 */
export const ensure_exquisite_corpse_game = readerMutation("exquisiteCorpse:ensure_exquisite_corpse_game", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const existing = await getCorpseGame(ctx, coupleId);
    if (existing) return { game_id: existing.id, created: false };

    await requirePartnerId(ctx, coupleId, userId);
    await requireGameSettings(ctx, coupleId);
    const id = newUuid();
    const now = nowIso();
    await ctx.db.insert("exquisite_corpse_games", {
      id,
      couple_id: coupleId,
      created_by_user_id: userId,
      turn_user_id: userId,
      turn_started_at: now,
      figure_number: 1,
      part_index: 0,
      figures_finished: 0,
      version: 1,
      created_at: now,
      updated_at: now,
    });
    return { game_id: id, created: true };
  },
});

/**
 * Everything the Exquisite corpse screen shows, for the caller. Subscribe to it after
 * `ensure_exquisite_corpse_game`. It does not read the clock.
 *
 * Result: `{ user_id, partner_user_id, couple_id, game, current_figure, recent_figures, ideas }`.
 * `game` is null before the game exists. `current_figure` is the figure in progress, or null between
 * figures. `recent_figures` are the latest 10 finished figures, newest first. A figure has `id`,
 * `number`, `starter_user_id`, `created_at`, `finished_at`, `name`, `my_reveal_seen_at`, `starred_by_me`,
 * and `parts` in drawing order. `name` is null until the feet drawer names the figure. A part has `id`,
 * `part_index`, `drawer_user_id`, `created_at`, `strip_media_asset_id`, `drawing_media_asset_id`, and `idea`. The drawing id and the idea are null
 * unless the caller drew the part or the figure is finished. The strip id is there for the head, body and legs.
 *
 * Only the drawer receives the public idea list for the next part. A verified phone deals
 * 12 entries locally so even the default chip stays private. Legacy games receive 12 directly.
 */
export const get_exquisite_corpse = readerQuery("exquisiteCorpse:get_exquisite_corpse", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const game = await getCorpseGame(ctx, coupleId);
    const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id ?? null;

    const current = game?.figure_id ? await getByUuid(ctx, "exquisite_corpse_figures", game.figure_id) : null;
    if (current && (current.game_id !== game?.id || current.couple_id !== coupleId ||
        current.number !== game.figure_number || current.finished_at !== undefined)) {
      return fail("42501", "the figure is not available");
    }
    const recent = [];
    if (game) {
      const figures = ctx.db
        .query("exquisite_corpse_figures")
        .withIndex("by_game_id_number", (q) => q.eq("game_id", game.id))
        .order("desc");
      for await (const figure of figures) {
        if (figure.couple_id !== coupleId || figure.finished_at === undefined) continue;
        recent.push(await figureJson(ctx, figure, userId));
        if (recent.length === RECENT_FIGURES) break;
      }
    }

    const settings = await getGameSettings(ctx, coupleId);
    const ideas = game && partnerId && settings && game.turn_user_id === userId
      ? await encryptionRequired(ctx, userId)
        ? ideaCatalog(settings.language, game.part_index)
        : dealIdeas(settings.language, game.part_index, deckSeed(game))
      : [];
    return {
      user_id: userId,
      partner_user_id: partnerId,
      couple_id: coupleId,
      data_epoch: dataEpoch(),
      game: game ? corpseGameJson(game) : null,
      current_figure: current ? await figureJson(ctx, current, userId) : null,
      recent_figures: recent,
      ideas,
    };
  },
});

// --- The turn ---------------------------------------------------------------

/**
 * Sends the caller's part. The head (index 0) starts the figure `p_figure_id`, which the phone made up,
 * and the body, legs and feet join it. The turn moves as `progressAfter` says: to the partner after
 * every part but the feet, which finish the figure and leave the turn with their drawer for the next
 * head. The partner gets a push unless the game is open on their phone. Every part counts as the
 * streak activity.
 *
 * `p_drawing_media_asset_id` is the full part. `p_strip_media_asset_id` is its bottom, clipped on the
 * phone: required for the head, body and legs, refused for the feet. `p_idea_id` is the idea on the chip, if
 * any. Its text is stored with the part. The request hash covers every argument.
 *
 * Result: `{ figure_id, part_id, part_index, figure_finished, created_at }`.
 */
export const submit_exquisite_corpse_part = readerMutation("exquisiteCorpse:submit_exquisite_corpse_part", {
  args: {
    p_game_id: v.string(),
    p_figure_id: v.string(),
    p_part_id: v.string(),
    p_part_index: v.number(),
    p_drawing_media_asset_id: v.string(),
    p_strip_media_asset_id: nullableString,
    p_idea_id: nullableString,
    p_idea_text: nullableString,
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const gameId = uuidArg(args.p_game_id);
    const figureId = uuidArg(args.p_figure_id);
    const partId = uuidArg(args.p_part_id);
    const partIndex = args.p_part_index;
    const drawingId = uuidArg(args.p_drawing_media_asset_id);
    const stripId = optionalUuidArg(args.p_strip_media_asset_id);
    const ideaId = args.p_idea_id ?? undefined;
    const ideaText = args.p_idea_text ?? undefined;
    const revision = uuidArg(args.p_client_operation_id);
    if (!isPartIndex(partIndex)) fail("22023", "part index must be 0, 1, 2, or 3");
    if (hasStrip(partIndex) && stripId === undefined) fail("22023", "the head, the body and the legs need a strip");
    if (!hasStrip(partIndex) && stripId !== undefined) fail("22023", "the feet take no strip");
    const encrypted = await encryptionRequired(ctx, userId);
    const game = await requireGame(ctx, userId, gameId);
    const existing = await getByUuid(ctx, "exquisite_corpse_figures", figureId);
    if (existing && existing.game_id === game.id && existing.finished_at === undefined &&
        existing.id !== game.figure_id) fail("23514", "this figure is out of date");
    const part = { id: partId, couple_id: game.couple_id, game_id: game.id };
    const checkAssets = async () => {
      await assertCorpseAssetUsable(ctx, userId, part, drawingId, "exquisite_corpse_drawing");
      if (stripId !== undefined) await assertCorpseAssetUsable(ctx, userId, part, stripId, "exquisite_corpse_strip");
    };
    if (encrypted) {
      if (ideaId !== undefined || ideaText !== undefined) {
        if (ideaId === undefined || ideaText === undefined) return refuseEncryption();
        const scope = {
          userId, coupleId: game.couple_id, object: `${figureId}:${partId}:${partIndex}`, revision, audience: "g" as const,
        };
        // A fixed width keeps the server from identifying the selected entry by its length.
        const id = await requireSealed(ctx, ideaId, { ...scope, kind: "creature_idea_id", maxBytes: 64 });
        const text = await requireSealed(ctx, ideaText, { ...scope, kind: "creature_idea", maxBytes: 128 });
        if (id.size !== 64 || text.size !== 128) return refuseEncryption();
      }
      await checkAssets();
    } else {
      if (ideaText !== undefined || ideaId?.trimStart().startsWith("p1.")) return refuseEncryption();
      if (ideaId !== undefined && findIdea(partIndex, ideaId, "en") === null) fail("22023", "the idea is not on the list for this part");
    }
    const request = ["submit_exquisite_corpse_part", gameId, figureId, partId, partIndex, drawingId, stripId ?? "", ideaId ?? ""];
    if (encrypted) request.push(ideaText ?? "");

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "submit_exquisite_corpse_part",
        scope: "games",
        request,
      }),
      async () => {
        if (game.turn_user_id !== userId) fail("42501", "it is not your turn");
        if (partIndex !== game.part_index) fail("23514", "this part is out of date");
        if (partIndex === 0) {
          if (game.figure_id !== undefined) fail("23514", "this figure is out of date");
          if (existing) uniqueViolation("exquisite_corpse_figures_pkey");
        } else if (figureId !== game.figure_id) {
          fail("23514", "this figure is out of date");
        } else if (!existing || existing.game_id !== game.id || existing.couple_id !== game.couple_id ||
            existing.number !== game.figure_number || existing.finished_at !== undefined) {
          fail("23514", "this figure is out of date");
        } else if (encrypted) {
          await requireProtectedParts(ctx, figureId, partIndex);
        }
        if (await getByUuid(ctx, "exquisite_corpse_parts", partId)) uniqueViolation("exquisite_corpse_parts_pkey");

        if (!encrypted) await checkAssets();
        const partnerId = await requirePartnerId(ctx, game.couple_id, userId);
        const idea = ideaId === undefined ? null : ideaText !== undefined
          ? { id: ideaId, text: ideaText }
          : findIdea(partIndex, ideaId, (await requireGameSettings(ctx, game.couple_id)).language);

        const now = nowIso();
        if (partIndex === 0) {
          await ctx.db.insert("exquisite_corpse_figures", {
            id: figureId,
            couple_id: game.couple_id,
            game_id: game.id,
            number: game.figure_number,
            starter_user_id: userId,
            created_at: now,
            updated_at: now,
          });
        }
        await ctx.db.insert("exquisite_corpse_parts", {
          id: partId,
          couple_id: game.couple_id,
          game_id: game.id,
          figure_id: figureId,
          figure_number: game.figure_number,
          part_index: partIndex,
          drawer_user_id: userId,
          drawing_media_asset_id: drawingId,
          strip_media_asset_id: stripId,
          idea_id: idea?.id,
          idea_text: idea?.text,
          ...(ideaText !== undefined && { idea_revision: revision }),
          created_at: now,
        });
        const next = progressAfter(game, partIndex, figureId, { drawer: userId, partner: partnerId });
        if (next.figureFinished) {
          const figure = await requireByUuid(ctx, "exquisite_corpse_figures", figureId);
          await ctx.db.patch(figure._id, { finished_at: now, updated_at: now });
        }
        await patchCorpseGame(ctx, game, {
          figure_id: next.figure_id,
          figure_number: next.figure_number,
          part_index: next.part_index,
          figures_finished: next.figures_finished,
          turn_user_id: next.turn_user_id,
          turn_started_at: now,
          turn_reminder_sent_at: undefined,
        });

        await enqueueGamePush(ctx, {
          kind: next.figureFinished ? "game_result" : "game_turn_ready",
          game_kind: "exquisite_corpse",
          couple_id: game.couple_id,
          game_id: game.id,
          round_id: figureId,
          actor_user_id: userId,
          recipient_user_id: partnerId,
          dedupe_key: next.figureFinished ? `exquisite_corpse:finished:${figureId}` : `exquisite_corpse:turn:${partId}`,
          skipIfPresent: true,
          ...(next.figureFinished ? {} : { step: turnPushPart(partIndex) }),
        });
        await applyCoupleActivity(ctx, {
          couple_id: game.couple_id,
          user_id: userId,
          couple_day_id: await getOrCreateCoupleDayAt(ctx, game.couple_id, now),
          activity_kind: "game_turn_completed",
          occurred_at: now,
          dedupe_key: `game_turn_completed:${partId}`,
          metadata: { game_id: game.id, figure_id: figureId, part_id: partId, kind: "exquisite_corpse" },
        });
        return { figure_id: figureId, part_id: partId, part_index: partIndex, figure_finished: next.figureFinished, created_at: now };
      },
    );
  },
});

// --- After the figure: reveal ----------------------------------------

/**
 * Records that the caller dismissed the finished figure's reveal. It sets the caller's own field once
 * and keeps the first time, so a second device or a retry changes nothing. The figure must be finished.
 *
 * The feet drawer names the figure here, because for them moving on is naming it. Until the figure
 * has a name their call needs `p_name`, 1 to 40 characters once whitespace collapses. Once it has one,
 * the first name stays and a later `p_name` is ignored, so a retry is safe. The partner, who did not
 * draw the feet, sends no `p_name`.
 *
 * Result: `{ figure_id, reveal_seen_at, name }`. `name` is the stored name, or null.
 */
export const mark_exquisite_corpse_reveal_seen = readerMutation("exquisiteCorpse:mark_exquisite_corpse_reveal_seen", {
  args: { p_figure_id: v.string(), p_name: nullableString },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const figure = await requireFinishedFigure(ctx, userId, uuidArg(args.p_figure_id));
    const namesIt = drewFeet(figure, userId);
    const sentName = args.p_name ?? undefined;
    if (!namesIt && sentName !== undefined) fail("22023", "only the feet drawer names the creature");
    if (namesIt && figure.name === undefined && sentName === undefined) fail("23514", "the creature needs a name");
    const encrypted = await encryptionRequired(ctx, userId);
    if (encrypted && figure.name !== undefined && !figure.named_by_user_id) return refuseEncryption();
    if (encrypted && sentName !== undefined) {
      if (figure.name === undefined) await requireProtectedParts(ctx, figure.id, 4);
      const header = await requireSealed(ctx, sentName, {
        userId, coupleId: figure.couple_id, kind: "creature_name", object: figure.id, revision: figure.id,
        audience: "s", maxBytes: 160,
      });
      if (!header.size) return refuseEncryption();
    } else if (sentName?.trimStart().startsWith("p1.")) return refuseEncryption();
    const name = figure.name ?? (encrypted || sentName === undefined ? sentName : requireGameTitle(sentName, "creature name"));
    const author = figure.named_by_user_id ?? (encrypted && namesIt && name ? userId : undefined);

    const now = nowIso();
    const earlier = revealSeenAt(figure, userId);
    const seenAt = earlier ?? now;
    if (earlier === undefined || name !== figure.name) {
      const seen = figure.starter_user_id === userId ? { starter_reveal_seen_at: seenAt } : { partner_reveal_seen_at: seenAt };
      await ctx.db.patch(figure._id, { ...seen, name, ...(author && { named_by_user_id: author }), updated_at: now });
    }
    return { figure_id: figure.id, reveal_seen_at: seenAt, name: name ?? null, ...(author && { named_by_user_id: author }) };
  },
});

// --- History ----------------------------------------------------------------

/**
 * The couple's finished figures, newest first by number and strictly before
 * `p_before_figure_number`. `p_limit` is capped at 50. With `p_starred_only` it returns only the
 * figures the caller favorited (see favorites.ts). It does not read the clock.
 *
 * Result: `{ figures, next_before_figure_number }`. Each figure has the shape of `get_exquisite_corpse`,
 * with every part visible. Pass `next_before_figure_number` as the next `p_before_figure_number`; it is
 * null when there are no more figures.
 */
export const get_exquisite_corpse_history = readerQuery("exquisiteCorpse:get_exquisite_corpse_history", {
  args: {
    p_starred_only: v.boolean(),
    p_before_figure_number: v.optional(v.union(v.null(), v.number())),
    p_limit: v.number(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    if (!Number.isFinite(args.p_limit) || args.p_limit < 1) fail("23514", "limit must be 1 or more");
    const before = args.p_before_figure_number ?? Number.MAX_SAFE_INTEGER;
    if (Number.isNaN(before)) fail("23514", "figure number cursor must be a number");
    const limit = Math.min(Math.floor(args.p_limit), MAX_HISTORY_PAGE);

    const found: CorpseFigure[] = [];
    let more = false;
    // Takes one figure more than the limit to learn whether another page exists.
    const take = (figure: CorpseFigure | null): boolean => {
      if (!figure || figure.couple_id !== coupleId || figure.finished_at === undefined) return false;
      if (found.length === limit) {
        more = true;
        return true;
      }
      found.push(figure);
      return false;
    };
    if (args.p_starred_only) {
      for await (const star of favoritesByOrdinalDesc(ctx, userId, "corpse_figure", before)) {
        if (star.couple_id !== coupleId) continue;
        if (take(await getByUuid(ctx, "exquisite_corpse_figures", star.target_id))) break;
      }
    } else {
      const figures = ctx.db
        .query("exquisite_corpse_figures")
        .withIndex("by_couple_id_number", (q) => q.eq("couple_id", coupleId).lt("number", before))
        .order("desc");
      for await (const figure of figures) {
        if (take(figure)) break;
      }
    }

    const result = [];
    for (const figure of found) result.push(await figureJson(ctx, figure, userId));
    return { figures: result, next_before_figure_number: more ? found[found.length - 1].number : null };
  },
});

/**
 * One finished figure by id, in the shape of the figures of `get_exquisite_corpse_history`. The
 * phone uses it to open a saved or searched creature that is not in a loaded page. Null when the
 * couple has no such finished figure.
 */
export const get_exquisite_corpse_figure = readerQuery("exquisiteCorpse:get_exquisite_corpse_figure", {
  args: { p_figure_id: v.string() },
  handler: readExquisiteCorpseFigure,
});

export async function readExquisiteCorpseFigure(ctx: ReaderCtx, args: { p_figure_id: string }) {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const figure = await getByUuid(ctx, "exquisite_corpse_figures", uuidArg(args.p_figure_id));
  if (!figure || figure.couple_id !== coupleId || figure.finished_at === undefined) return null;
  return await figureJson(ctx, figure, userId);
}
