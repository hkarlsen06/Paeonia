import type { Doc } from "../_generated/dataModel";
import * as topics from "./consensio";
import { resetCreations } from "./creationReset";
import { getByUuid, type WriterCtx } from "./db";
import * as draw from "./drawAndGuess";
import { resumeFirstDay } from "./firstDay";
import { getGameSettings } from "./games";
import * as spots from "./guessMySpot";
import { retireLegacyGameRounds } from "./legacyGames";
import { resumeLocation } from "./locationEpoch";
import * as meld from "./mindMeld";
import { getPiccanteGame, newPiccanteState, preservePiccanteRound } from "./piccante";
import { nowIso } from "./time";

type Account = Doc<"encryption_accounts">;
type Period = Pick<Doc<"encryption_epochs">, "couple_id" | "generation">;

/** Follow every account change since the partners last agreed, even if an intermediate
 * unconfirmed pairing expired. An ordinary rotation carries forward the older archive. */
async function lostArchive(ctx: WriterCtx, owner: Account, previous: Doc<"encryption_epochs">) {
  const before = previous.creator_id === owner.user_id ? previous.creator_archive_id : previous.partner_archive_id;
  if (before === owner.archive_id) return false;
  const records = await ctx.db.query("encryption_accounts")
    .withIndex("by_user_current", q => q.eq("user_id", owner.user_id)).collect();
  const generation = records.find(account => account.archive_id === before)?.generation;
  return generation === undefined || records.some(row => row.generation > generation && row.installation?.kind !== "rotate");
}

/** Only a mutually accepted epoch can reset active play and sensitive live status.
 * A login or one-sided key proposal leaves the other person’s data untouched. */
export async function resumeAfterKeyChange(ctx: WriterCtx, firstNew: Period, owners: [Account, Account]) {
  const { couple_id: couple } = firstNew;
  const previous = await ctx.db.query("encryption_epochs")
    .withIndex("by_couple_generation", q => q.eq("couple_id", couple).lt("generation", firstNew.generation))
    .filter(q => q.neq(q.field("accepted_by"), undefined)).order("desc").first();
  const lost = new Set<string>();
  if (previous) {
    for (const account of owners) {
      if (await lostArchive(ctx, account, previous)) lost.add(account.user_id);
    }
  }
  const now = nowIso();
  await resumeFirstDay(ctx, couple, lost, now);
  if (!previous) {
    await retireLegacyGameRounds(ctx, couple, now);
    return;
  }
  await resumeLocation(ctx, couple, lost, now);
  // Tags are derived from the current epoch, so even two intact archives can't score a cross-epoch guess.
  await resumeDrawing(ctx, couple, now, lost);
  await resumeMeld(ctx, couple, now, lost);
  await resumeTopics(ctx, couple, now);
  if (lost.size > 0) {
    await resetCreations(ctx, couple, now);
    await resumeSpots(ctx, couple, now);
    await resumePiccante(ctx, couple, now, lost);
  }
}

async function resumeDrawing(ctx: WriterCtx, couple: string, now: string, lost: Set<string>) {
  const game = await draw.getGame(ctx, couple, "draw_and_guess");
  if (!game) return;
  const histories = { ...game.word_histories };
  let changed = false;
  for (const owner of lost) {
    if (histories[owner]) {
      delete histories[owner];
      changed = true;
    }
  }
  const deck = changed ? { word_histories: histories } : {};
  if (game.state === "choosing_word") {
    if (changed) await draw.patchGame(ctx, game, deck);
    return;
  }
  const move = await getByUuid(ctx, "game_moves", game.current_round_id);
  if (!move || move.game_id !== game.id || move.couple_id !== couple) return;
  if (move.state !== "drawing" && move.state !== "guessing") return;
  await draw.patchMove(ctx, move, { state: "missed", ended_at: now, word_tag: undefined,
    drawer_result_seen_at: now, guesser_result_seen_at: now });
  await draw.patchGame(ctx, game, { ...deck, state: "choosing_word", turn_number: game.turn_number + 1,
    turn_started_at: now, turn_reminder_sent_at: undefined, word_choices: undefined });
}

async function resumeMeld(ctx: WriterCtx, couple: string, now: string, lost: Set<string>) {
  const game = await meld.newestGame(ctx, couple);
  if (game?.state !== "playing") return;
  const round = await ctx.db.query("mind_meld_rounds")
    .withIndex("by_game_id_round_number", q => q.eq("game_id", game.id)).order("desc").first();
  const words = round?.state === "open" ? await ctx.db.query("mind_meld_words")
    .withIndex("by_round_id_user_id", q => q.eq("round_id", round.id)).collect() : [];
  if (!lost.size && !words.length) return;
  for (const word of words) await ctx.db.patch(word._id, { word_tags: undefined });
  if (round?.state === "open") {
    await ctx.db.patch(round._id, { waiting_since: undefined, reminder_sent_at: undefined, updated_at: now });
  }
  await meld.patchGame(ctx, game, { state: "ended", end_reason: "restart", ended_at: now });
}

async function resumeTopics(ctx: WriterCtx, couple: string, now: string) {
  const game = await topics.getCoupleGame(ctx, couple);
  if (!game) return;
  const [round] = await topics.newestRounds(ctx, game.id, 1);
  if (!round || topics.isGuessed(round)) return;
  const language = (await getGameSettings(ctx, couple))?.language ?? round.language ?? "en";
  await ctx.db.patch(round._id, { retired_at: now, spot_table: undefined, updated_at: now });
  await topics.patchGame(ctx, game, { turn_user_id: round.placer_user_id, turn_started_at: now,
    turn_reminder_sent_at: undefined, choices: await topics.drawTopicChoices(ctx, couple, language) });
}

async function resumeSpots(ctx: WriterCtx, couple: string, now: string) {
  const game = await spots.getCoupleGame(ctx, couple);
  if (!game) return;
  const [round] = await spots.newestRounds(ctx, game.id, 1);
  // The guess releases the spot and ends the turn. Either phone can report
  // the distance later, including after the partners verify again.
  if (!round || round.deleted_at || spots.isGuessed(round)) return;
  // Retain the author's unreleased photo and spot for their own export. A cancelled round
  // is never a guessed round and never grants additional access.
  await ctx.db.patch(round._id, { retired_at: now, updated_at: now });
  await spots.patchGame(ctx, game, { turn_user_id: round.sender_user_id,
    turn_started_at: now, turn_reminder_sent_at: undefined });
}

async function resumePiccante(ctx: WriterCtx, couple: string, now: string, lost: Set<string>) {
  const game = await getPiccanteGame(ctx, couple);
  if (!game) return;
  const latest = await ctx.db.query("piccante_results")
    .withIndex("by_couple_id_game_number", q => q.eq("couple_id", couple)).order("desc").first();
  if (latest) {
    const seen = new Set([...latest.seen_by_user_ids, ...lost]);
    await ctx.db.patch(latest._id, { seen_by_user_ids: [...seen] });
  }
  const { starter_user_id: starter, partner_user_id: partner, game_number: number, phase, chilis } = game.state;
  if (!chilis.length && phase !== "finished") return;
  await preservePiccanteRound(ctx, game, now);
  const state = phase === "finished"
    ? newPiccanteState(partner, starter, number + 1, now, true)
    : newPiccanteState(starter, partner, number + 1, now, true);
  await ctx.db.patch(game._id, { state, version: game.version + 1,
    turn_started_at: now, turn_reminder_sent_at: undefined, updated_at: now });
}
