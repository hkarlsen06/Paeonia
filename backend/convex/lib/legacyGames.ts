import type { Doc } from "../_generated/dataModel";
import { findCurrentCouple, listActiveMembers } from "./access";
import { stakeObject } from "./boardGameProtection";
import * as topics from "./consensio";
import { detachFigure, detachStory } from "./creationReset";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./db";
import * as draw from "./drawAndGuess";
import { getCorpseGame, requireProtectedParts } from "./exquisiteCorpse";
import { getGameSettings } from "./games";
import * as spots from "./guessMySpot";
import {
  activeImportCouple, field, importPage, noImports, unsupportedImport, type ImportEdit, type ImportField, type ImportScope,
  type LegacySource,
} from "./legacySource";
import {
  canonicalBase64, consensioTopic, creationText, drawAnswer, guessPin, guessSpot, mindMeldWord, padded, piccanteNote, piccanteTiles,
  spotDigits, stakeText, type CreationField,
} from "./legacyGamesFormat";
import * as meld from "./mindMeld";
import { getPiccanteGame, hasLegacySecrets, newPiccanteState, preservePiccanteRound } from "./piccante";
import { getStoryChainGame } from "./storyChain";
import { nowIso } from "./time";

// The owner's device seals what the owner wrote, one table per source. A row someone else wrote,
// a round still being played, a deleted round or a row of another couple is never offered.

type Read = ImportEdit | typeof unsupportedImport | null;
type Paired = ImportScope & { coupleId: string; partnerId: string };

function paired(scope: ImportScope): scope is Paired {
  return !!scope.coupleId && !!scope.partnerId && scope.userId !== scope.partnerId;
}

const MAX_MARK_BYTES = 48 * 1024;
/** Pages stay under the phone's 96 fields: a story holds up to 33 of one author's, a Piccante hide 27. */
const PAGE = 12;
const STORY_PAGE = 2;
const PICCANTE_PAGE = 3;

async function own<T extends { couple_id: string }>(
  ctx: ReaderCtx, scope: ImportScope, table: Parameters<ReaderCtx["db"]["normalizeId"]>[0], id: string,
): Promise<T | null> {
  if (!paired(scope)) return null;
  const key = ctx.db.normalizeId(table, id);
  const row = key && await ctx.db.get(key) as T | null;
  return row && row.couple_id === scope.coupleId && await activeImportCouple(ctx, scope, row.couple_id) ? row : null;
}

function edit(fields: ImportField[], apply: (writer: WriterCtx, sealed: string[]) => Promise<void>): ImportEdit {
  return { fields, apply };
}

function binary(item: ImportField): ImportField {
  return { ...item, encoding: "base64" };
}

const legacyText = (value: string | undefined): value is string => value !== undefined && !value.startsWith("p1.");

// --- Board games ---------------------------------------------------------------

type BoardGame = Doc<"board_games">;

const boardScan = (numItems: number): LegacySource["scan"] => async (ctx, scope, cursor) => {
  if (!paired(scope)) return noImports;
  return importPage(await ctx.db.query("board_games")
    .withIndex("by_couple_id_kind", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems, cursor }));
};

/** The stake the current game's starter wrote with the first move. */
const boardStakes: LegacySource = {
  scan: boardScan(PAGE),
  async read(ctx, scope, id, revision) {
    const game = await own<BoardGame>(ctx, scope, "board_games", id);
    if (!game || !legacyText(game.stake) || game.stake_revision !== undefined || game.first_user_id !== scope.userId ||
        (game.stake_by_user_id ?? scope.userId) !== scope.userId) return null;
    const stake = stakeText(game.stake);
    if (!stake) return unsupportedImport;
    return edit([field("board_stake", stakeObject(game.id, game.game_number), revision, stake, 240)], async (writer, [sealed]) => {
      await writer.db.patch(game._id, { stake: sealed, stake_revision: revision });
    });
  },
};

/** The stake of the last finished game, kept on the row after a rematch. */
const boardPreviousStakes: LegacySource = {
  scan: boardScan(PAGE),
  async read(ctx, scope, id, revision) {
    const game = await own<BoardGame>(ctx, scope, "board_games", id);
    const previous = game?.previous;
    if (!game || !previous || !legacyText(previous.stake) || previous.stake_revision !== undefined ||
        previous.first_user_id !== scope.userId || previous.game_number >= game.game_number) return null;
    const stake = stakeText(previous.stake);
    if (!stake) return unsupportedImport;
    return edit([field("board_stake", stakeObject(game.id, previous.game_number), revision, stake, 240)], async (writer, [sealed]) => {
      await writer.db.patch(game._id, { previous: { ...previous, stake: sealed, stake_revision: revision } });
    });
  },
};

const boardHistory: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("board_game_history")
      .withIndex("by_couple_id_kind_game_number", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const row = await own<Doc<"board_game_history">>(ctx, scope, "board_game_history", id);
    if (!row || !legacyText(row.stake) || row.stake_revision !== undefined || row.first_user_id !== scope.userId) return null;
    // (couple_id, kind) is unique and history is only ever removed with that row, so a game
    // number below the current one belongs to it.
    const game = await ctx.db.query("board_games")
      .withIndex("by_couple_id_kind", q => q.eq("couple_id", row.couple_id).eq("kind", row.kind)).unique();
    const gameId = row.game_id ?? (game && (game.game_number > row.game_number ||
      (game.game_number === row.game_number && game.status === "finished")) ? game.id : undefined);
    const stake = stakeText(row.stake);
    if (!stake || !gameId) return unsupportedImport;
    return edit([field("board_stake", stakeObject(gameId, row.game_number), revision, stake, 240)], async (writer, [sealed]) => {
      await writer.db.patch(row._id, { stake: sealed, stake_revision: revision, game_id: gameId });
    });
  },
};

/** The couple a user is the only member of, the one a personal mark was drawn in. */
async function soloCouple(ctx: ReaderCtx, userId: string) {
  const couple = await findCurrentCouple(ctx, userId);
  if (!couple) return null;
  const members = await listActiveMembers(ctx, couple.id);
  return members.length === 1 && members[0]!.user_id === userId && members[0]!.left_at === undefined ? couple.id : null;
}

/** A partner's own mark. Shared once paired, personal before the partner joined. */
const boardMarks: LegacySource = {
  async scan(ctx, scope, cursor) {
    const coupleId = paired(scope) ? scope.coupleId : await soloCouple(ctx, scope.userId);
    if (!coupleId) return noImports;
    return importPage(await ctx.db.query("board_game_marks")
      .withIndex("by_couple_id_user_id", q => q.eq("couple_id", coupleId).eq("user_id", scope.userId))
      .paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const key = ctx.db.normalizeId("board_game_marks", id);
    const mark = key && await ctx.db.get(key);
    if (!mark || mark.user_id !== scope.userId || mark.drawing_revision !== undefined || !legacyText(mark.drawing)) return null;
    const shared = paired(scope);
    if (shared ? mark.couple_id !== scope.coupleId || !(await activeImportCouple(ctx, scope, mark.couple_id))
      : mark.couple_id !== await soloCouple(ctx, scope.userId)) return null;
    const drawing = canonicalBase64(mark.drawing, MAX_MARK_BYTES);
    if (!drawing) return unsupportedImport;
    const item = binary(field("board_mark", scope.userId, revision, drawing, MAX_MARK_BYTES, shared ? "s" : "p"));
    return edit([item], async (writer, [sealed]) => {
      await writer.db.patch(mark._id, { drawing: sealed, drawing_revision: revision });
    });
  },
};

// --- Draw & Guess --------------------------------------------------------------

const ended = (move: Doc<"game_moves">) => move.state === "solved" || move.state === "missed";

const drawWords: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("game_moves")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id) {
    const move = await own<Doc<"game_moves">>(ctx, scope, "game_moves", id);
    if (!move || move.drawer_user_id !== scope.userId || move.sealed_word !== undefined || !legacyText(move.word)) return null;
    const word = drawAnswer(move.word);
    // An open legacy round is ended by retireLegacyGameRounds before anyone imports.
    if (!ended(move) || !word) return unsupportedImport;
    // The format binds the word to the round itself.
    return edit([field("draw_guess_word", move.id, move.id, word, 160)], async (writer, [sealed]) => {
      // A catalog id names the word, so it leaves with it.
      await writer.db.patch(move._id, { sealed_word: sealed, word: undefined, word_id: undefined });
    });
  },
};

const drawGuesses: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("game_guesses")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id) {
    const guess = await own<Doc<"game_guesses">>(ctx, scope, "game_guesses", id);
    if (!guess || guess.user_id !== scope.userId || guess.sealed_text !== undefined || !legacyText(guess.text)) return null;
    const move = await getByUuid(ctx, "game_moves", guess.move_id);
    if (!move || move.couple_id !== guess.couple_id || move.guesser_user_id !== scope.userId) return null;
    const text = drawAnswer(guess.text);
    if (!ended(move) || !text) return unsupportedImport;
    return edit([field("draw_guess_guess", move.id, guess.id, text, 160)], async (writer, [sealed]) => {
      await writer.db.patch(guess._id, { sealed_text: sealed, text: undefined });
    });
  },
};

// --- Mind Meld -----------------------------------------------------------------

const mindMeldWords: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("mind_meld_words")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const word = await own<Doc<"mind_meld_words">>(ctx, scope, "mind_meld_words", id);
    if (!word || word.user_id !== scope.userId || word.sealed_word !== undefined || !legacyText(word.word)) return null;
    const round = await getByUuid(ctx, "mind_meld_rounds", word.round_id);
    const game = round && await getByUuid(ctx, "mind_meld_games", round.game_id);
    if (!round || !game || round.couple_id !== word.couple_id || round.game_id !== word.game_id || game.couple_id !== word.couple_id) {
      return null;
    }
    const text = mindMeldWord(word.word);
    // A word waiting in a game in play can't meet a sealed one. Retirement ends that game first.
    if ((round.state === "open" && game.state === "playing") || !text) return unsupportedImport;
    return edit([field("mind_meld_word", round.id, revision, text, 128, "g")], async (writer, [sealed]) => {
      await writer.db.patch(word._id, { sealed_word: sealed, word_revision: revision, word: undefined, match_key: undefined });
    });
  },
};

// --- Consensio -----------------------------------------------------------------

const consensioRounds: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("consensio_rounds")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const round = await own<Doc<"consensio_rounds">>(ctx, scope, "consensio_rounds", id);
    if (!round) return null;
    const closed = topics.isGuessed(round) || round.retired_at !== undefined;
    if (round.placer_user_id === scope.userId) {
      if (round.sealed_topic !== undefined || round.sealed_spot !== undefined || round.subject === undefined) return null;
      const topic = consensioTopic(round);
      const spot = spotDigits(round.spot);
      if (!closed || !topic || !spot) return unsupportedImport;
      return edit([
        field("consensio_topic", round.id, revision, topic, topics.SEALED_TOPIC_BYTES),
        field("consensio_spot", round.id, revision, spot, topics.SEALED_SPOT_BYTES, "g"),
      ], async (writer, [sealedTopic, sealedSpot]) => {
        await writer.db.patch(round._id, {
          sealed_topic: sealedTopic, sealed_spot: sealedSpot, content_revision: revision,
          topic_id: undefined, language: undefined, subject: undefined, left_end: undefined, right_end: undefined, spot: undefined,
        });
      });
    }
    if (round.guesser_user_id !== scope.userId || round.sealed_guess !== undefined || round.guess === undefined) return null;
    const guess = spotDigits(round.guess);
    if (!topics.isGuessed(round) || !guess) return unsupportedImport;
    return edit([field("consensio_guess", round.id, revision, guess, topics.SEALED_SPOT_BYTES)], async (writer, [sealed]) => {
      await writer.db.patch(round._id, { sealed_guess: sealed, guess_revision: revision, guess: undefined });
    });
  },
};

// --- Guess my spot -------------------------------------------------------------

const guessMySpotRounds: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("guess_my_spot_rounds")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const round = await own<Doc<"guess_my_spot_rounds">>(ctx, scope, "guess_my_spot_rounds", id);
    if (!round || round.deleted_at !== undefined) return null;
    if (round.sender_user_id === scope.userId) {
      if (round.sealed_spot !== undefined || round.spot_latitude === undefined) return null;
      const spot = guessSpot(round);
      if (!(spots.isGuessed(round) || round.retired_at !== undefined) || !spot) return unsupportedImport;
      return edit([field("guess_spot", round.id, revision, spot, 1_024, "g")], async (writer, [sealed]) => {
        await writer.db.patch(round._id, {
          sealed_spot: sealed, spot_revision: revision, spot_latitude: undefined, spot_longitude: undefined,
          place_name: undefined, place_city: undefined, place_country_code: undefined, taken_on: undefined,
        });
      });
    }
    if (round.guesser_user_id !== scope.userId || round.sealed_guess !== undefined || round.guess_latitude === undefined) return null;
    const pin = guessPin(round.guess_latitude, round.guess_longitude);
    if (!spots.isGuessed(round) || !pin) return unsupportedImport;
    return edit([field("guess_spot_guess", round.id, revision, pin, 64)], async (writer, [sealed]) => {
      await writer.db.patch(round._id, {
        sealed_guess: sealed, guess_revision: revision, guess_latitude: undefined, guess_longitude: undefined,
      });
    });
  },
};

// --- Piccante ------------------------------------------------------------------

type PiccanteState = Doc<"piccante_results">["state"];

/**
 * The owner's hide of a finished round. Only a finished round qualifies: its chili is already
 * released, and the page's salts are gone once it commits. The round turns sealed when both hides are.
 */
async function piccanteHide(
  scope: Paired, gameId: string, state: PiccanteState, revision: string, entropy: string | undefined,
  write: (writer: WriterCtx, state: PiccanteState) => Promise<void>,
): Promise<Read> {
  const index = state.chilis.findIndex((chili) => chili.user_id === scope.userId);
  const mine = state.chilis[index];
  if (!mine || mine.sealed !== undefined || (mine.tile === undefined && mine.note === undefined)) return null;
  const size = state.size;
  const note = piccanteNote(mine.note);
  if (state.phase !== "finished" || !size || ![3, 4, 5].includes(size) || mine.tile === undefined ||
      !Number.isInteger(mine.tile) || mine.tile < 0 || mine.tile >= size * size || !note ||
      !entropy || !/^[0-9a-f]{64}$/.test(entropy) ||
      ![state.starter_user_id, state.partner_user_id].includes(scope.partnerId)) return unsupportedImport;
  const object = `${gameId}:${state.game_number}`;
  const tiles = await piccanteTiles(entropy, gameId, state.game_number, scope.userId, mine.tile, size * size);
  const fields = [
    ...tiles.openings.map((opening, cell) => binary(field("piccante_tile", `${object}:${cell}`, revision, opening, 17, "g"))),
    binary(field("piccante_chili", object, revision, tiles.chili, 17, "g")),
    field("piccante_note", object, revision, note, 240, "g"),
  ];
  return edit(fields, async (writer, sealed) => {
    const cells = size * size;
    const hide = {
      revision, commitments: tiles.commitments, openings: sealed.slice(0, cells), chili: sealed[cells]!, note: sealed[cells + 1]!,
    };
    const chilis = state.chilis.map((chili, i) => i === index ? { user_id: chili.user_id, sealed: hide } : chili);
    // The partner's sniff answer was about this hide. Its opening carries it now.
    const sniffs = state.sniffs.map((sniff) => sniff.user_id === scope.userId ? sniff : { tile: sniff.tile, user_id: sniff.user_id });
    const complete = chilis.every((chili) => chili.sealed !== undefined && chili.tile === undefined && chili.note === undefined);
    await write(writer, { ...state, chilis, sniffs, ...(complete && { sealed: true }) });
  });
}

const piccanteResults: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("piccante_results")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PICCANTE_PAGE, cursor }));
  },
  async read(ctx, scope, id, revision, entropy) {
    const result = await own<Doc<"piccante_results">>(ctx, scope, "piccante_results", id);
    if (!result || !paired(scope) || result.state.game_number !== result.game_number) return null;
    return piccanteHide(scope, result.game_id, result.state, revision, entropy, async (writer, state) => {
      await writer.db.patch(result._id, { state });
    });
  },
};

/** The finished round still on the game row until a rematch replaces it. */
const piccanteGames: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("piccante_games")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PICCANTE_PAGE, cursor }));
  },
  async read(ctx, scope, id, revision, entropy) {
    const game = await own<Doc<"piccante_games">>(ctx, scope, "piccante_games", id);
    if (!game || !paired(scope)) return null;
    return piccanteHide(scope, game.id, game.state, revision, entropy, async (writer, state) => {
      await writer.db.patch(game._id, { state });
    });
  },
};

// --- Story Chain ---------------------------------------------------------------

type Story = Doc<"story_chain_stories">;

/** Every part of a story this user wrote: the opening as starter, their lines and their title. */
const stories: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("story_chain_stories")
      .withIndex("by_couple_id_story_number", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: STORY_PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const story = await own<Story>(ctx, scope, "story_chain_stories", id);
    if (!story) return null;
    const fields: ImportField[] = [];
    let unsupported = false;
    const add = (kind: CreationField, object: string, raw: string, maxBytes: number) => {
      const value = creationText(kind, raw);
      if (value === null) unsupported = true;
      else fields.push(field(kind, object, revision, value, maxBytes));
    };
    const opening = story.starter_user_id === scope.userId && story.opening_revision === undefined &&
      (legacyText(story.opening_id) || legacyText(story.opening_text));
    if (opening) {
      // The phone opens both together, so a story with only one of them stays legacy.
      if (!legacyText(story.opening_id) || !legacyText(story.opening_text)) unsupported = true;
      else {
        add("story_opening_id", story.id, story.opening_id, 64);
        add("story_opening", story.id, story.opening_text, 256);
      }
    }
    const lines = story.lines.filter((line) => line.author_user_id === scope.userId && line.revision === undefined &&
      legacyText(line.text));
    for (const line of lines) {
      const object = `${story.id}:${line.id}`;
      add("story_line", object, line.text, 960);
      if (line.dare_word !== undefined) add("story_dare", object, line.dare_word, 80);
      if (line.dare_word_id !== undefined) {
        if (line.dare_word === undefined) unsupported = true;
        else add("story_dare_id", object, line.dare_word_id, 64);
      }
    }
    const title = story.titled_by_user_id === scope.userId && story.title_revision === undefined && legacyText(story.title);
    if (title) add("story_title", story.id, story.title!, 160);
    if (unsupported) return unsupportedImport;
    if (!fields.length) return null;
    return edit(fields, async (writer, sealed) => {
      const next = sealed[Symbol.iterator]();
      const take = () => next.next().value as string;
      const openingPatch = opening ? { opening_id: take(), opening_text: take(), opening_revision: revision } : {};
      const mine = new Set(lines.map((line) => line.id));
      const patchedLines = story.lines.map((line) => !mine.has(line.id) ? line : {
        ...line, text: take(), ...(line.dare_word !== undefined && { dare_word: take() }),
        ...(line.dare_word_id !== undefined && { dare_word_id: take() }), revision,
      });
      await writer.db.patch(story._id, {
        ...openingPatch, lines: patchedLines, ...(title && { title: take(), title_revision: revision }),
      });
    });
  },
};

// --- Exquisite corpse ----------------------------------------------------------

/** The feet drawer names a finished figure. Names arrived with that rule, so the drawer is the author. */
const corpseNames: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("exquisite_corpse_figures")
      .withIndex("by_couple_id_number", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id) {
    const figure = await own<Doc<"exquisite_corpse_figures">>(ctx, scope, "exquisite_corpse_figures", id);
    if (!figure || !legacyText(figure.name) || figure.finished_at === undefined) return null;
    const feet = await ctx.db.query("exquisite_corpse_parts")
      .withIndex("by_figure_id_part_index", q => q.eq("figure_id", figure.id).eq("part_index", 3)).unique();
    const author = figure.named_by_user_id ?? (feet && figure.starter_user_id !== feet.drawer_user_id ? feet.drawer_user_id : undefined);
    if (author !== scope.userId) return null;
    const name = creationText("creature_name", figure.name);
    if (!name) return unsupportedImport;
    // The first name is immutable, so the format binds it to the figure.
    return edit([field("creature_name", figure.id, figure.id, name, 160)], async (writer, [sealed]) => {
      await writer.db.patch(figure._id, { name: sealed, named_by_user_id: scope.userId });
    });
  },
};

const corpseIdeas: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("exquisite_corpse_parts")
      .withIndex("by_couple_id", q => q.eq("couple_id", scope.coupleId)).paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const part = await own<Doc<"exquisite_corpse_parts">>(ctx, scope, "exquisite_corpse_parts", id);
    if (!part || part.drawer_user_id !== scope.userId || part.idea_revision !== undefined ||
        !(legacyText(part.idea_id) || legacyText(part.idea_text))) return null;
    const ideaId = part.idea_id === undefined ? null : creationText("creature_idea_id", part.idea_id);
    const idea = part.idea_text === undefined ? null : creationText("creature_idea", part.idea_text);
    if (!ideaId || !idea) return unsupportedImport;
    const object = `${part.figure_id}:${part.id}:${part.part_index}`;
    return edit([
      field("creature_idea_id", object, revision, ideaId, 64, "g"),
      field("creature_idea", object, revision, idea, 128, "g"),
    ], async (writer, [sealedId, sealedText]) => {
      await writer.db.patch(part._id, { idea_id: sealedId, idea_text: sealedText, idea_revision: revision });
    });
  },
};

/** A stopped round never gets a public reveal. Only its author's personal key can reopen this copy. */
const retiredPiccante: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("piccante_retired_hides")
      .withIndex("by_couple_id_user_id", q => q.eq("couple_id", scope.coupleId).eq("user_id", scope.userId))
      .paginate({ numItems: PAGE, cursor }));
  },
  async read(ctx, scope, id, revision) {
    const row = await own<Doc<"piccante_retired_hides">>(ctx, scope, "piccante_retired_hides", id);
    if (!row || row.user_id !== scope.userId || row.revision !== undefined) return null;
    const { tile, note, size } = row;
    if (![3, 4, 5].includes(size) || tile === undefined || !Number.isInteger(tile) ||
        tile < 0 || tile >= size * size || piccanteNote(note) === null) return unsupportedImport;
    const value = padded(JSON.stringify({ tile, note }), 512);
    if (!value) return unsupportedImport;
    const object = row.game_id + ":" + row.game_number;
    return edit([field("piccante_interrupted", object, revision, value, 512, "p")], async (writer, sealed) => {
      await writer.db.patch(row._id, { tile: undefined, note: undefined, sealed_choice: sealed[0]!, revision });
    });
  },
};

/** Keyed by table, one alias per pass. Finished Piccante results need the page's entropy. */
export const gameSources = {
  board_games: boardStakes,
  board_games_previous: boardPreviousStakes,
  board_game_history: boardHistory,
  board_game_marks: boardMarks,
  game_moves: drawWords,
  game_guesses: drawGuesses,
  mind_meld_words: mindMeldWords,
  consensio_rounds: consensioRounds,
  guess_my_spot_rounds: guessMySpotRounds,
  piccante_results: piccanteResults,
  piccante_games: piccanteGames,
  story_chain_stories: stories,
  exquisite_corpse_figures: corpseNames,
  exquisite_corpse_parts: corpseIdeas,
  piccante_retired_hides: retiredPiccante,
} satisfies Record<string, LegacySource>;

// --- First epoch ---------------------------------------------------------------

export type RetiredGameRounds = {
  drawAndGuess: boolean; mindMeld: boolean; consensio: boolean; guessMySpot: boolean;
  storyChain: boolean; exquisiteCorpse: boolean; piccante: boolean;
};

/**
 * Call once when the couple's first epoch is accepted. A legacy turn holding a hidden value can't
 * meet a sealed one, so it ends the way a later key change ends it. Every word, spot, drawing,
 * guess, line and hide that was finished stays for its author's import, nothing new scores, and
 * no authored row is deleted. A game already encrypted is left alone, so running it again changes nothing.
 */
export async function retireLegacyGameRounds(ctx: WriterCtx, coupleId: string, now = nowIso()): Promise<RetiredGameRounds> {
  return {
    drawAndGuess: await retireDrawing(ctx, coupleId, now),
    mindMeld: await retireMeld(ctx, coupleId, now),
    consensio: await retireTopic(ctx, coupleId, now),
    guessMySpot: await retireSpot(ctx, coupleId, now),
    storyChain: await retireStory(ctx, coupleId, now),
    exquisiteCorpse: await retireFigure(ctx, coupleId, now),
    piccante: await retirePiccante(ctx, coupleId, now),
  };
}

/** The open round ends as missed with no points, as `resumeDrawing` does. */
async function retireDrawing(ctx: WriterCtx, coupleId: string, now: string) {
  const game = await draw.getGame(ctx, coupleId, "draw_and_guess");
  if (!game || game.state === "choosing_word") return false;
  const move = await getByUuid(ctx, "game_moves", game.current_round_id);
  if (!move || move.game_id !== game.id || move.couple_id !== coupleId || ended(move) || move.sealed_word !== undefined) return false;
  await draw.patchMove(ctx, move, { state: "missed", ended_at: now, word_tag: undefined,
    drawer_result_seen_at: move.drawer_result_seen_at ?? now, guesser_result_seen_at: move.guesser_result_seen_at ?? now });
  await draw.patchGame(ctx, game, { state: "choosing_word", turn_number: game.turn_number + 1,
    turn_started_at: now, turn_reminder_sent_at: undefined, word_choices: undefined });
  return true;
}

/**
 * A game in play with a legacy word in any round ends as a restart, as `resumeMeld` does. A
 * sealed word can't build on a revealed legacy one either, even when the open round is still empty.
 */
async function retireMeld(ctx: WriterCtx, coupleId: string, now: string) {
  const game = await meld.newestGame(ctx, coupleId);
  if (game?.state !== "playing") return false;
  const rounds = await ctx.db.query("mind_meld_rounds")
    .withIndex("by_game_id_round_number", q => q.eq("game_id", game.id)).order("desc").collect();
  let legacy = false;
  for (const round of rounds) {
    const words = await ctx.db.query("mind_meld_words").withIndex("by_round_id_user_id", q => q.eq("round_id", round.id)).collect();
    if (words.some((word) => word.sealed_word === undefined)) {
      legacy = true;
      break;
    }
  }
  if (!legacy) return false;
  const [open] = rounds;
  if (open?.state === "open") await ctx.db.patch(open._id, { waiting_since: undefined, reminder_sent_at: undefined, updated_at: now });
  await meld.patchGame(ctx, game, { state: "ended", end_reason: "restart", ended_at: now });
  return true;
}

/** The placer places again. The round stays in their archive, as `resumeTopics` keeps it. */
async function retireTopic(ctx: WriterCtx, coupleId: string, now: string) {
  const game = await topics.getCoupleGame(ctx, coupleId);
  if (!game) return false;
  const [round] = await topics.newestRounds(ctx, game.id, 1);
  if (!round || topics.isGuessed(round) || round.sealed_spot !== undefined) return false;
  const language = (await getGameSettings(ctx, coupleId))?.language ?? round.language ?? "en";
  await ctx.db.patch(round._id, { retired_at: now, spot_table: undefined, updated_at: now });
  await topics.patchGame(ctx, game, { turn_user_id: round.placer_user_id, turn_started_at: now,
    turn_reminder_sent_at: undefined, choices: await topics.drawTopicChoices(ctx, coupleId, language) });
  return true;
}

/** The sender sends again. The photo and spot stay in their archive, as `resumeSpots` keeps them. */
async function retireSpot(ctx: WriterCtx, coupleId: string, now: string) {
  const game = await spots.getCoupleGame(ctx, coupleId);
  if (!game) return false;
  const [round] = await spots.newestRounds(ctx, game.id, 1);
  if (!round || round.deleted_at || spots.isGuessed(round) || round.sealed_spot !== undefined) return false;
  await ctx.db.patch(round._id, { retired_at: now, updated_at: now });
  await spots.patchGame(ctx, game, { turn_user_id: round.sender_user_id, turn_started_at: now, turn_reminder_sent_at: undefined });
  return true;
}

/** An unfinished story with a part written before encryption is set aside unfinished, as after key loss. */
async function retireStory(ctx: WriterCtx, coupleId: string, now: string) {
  const game = await getStoryChainGame(ctx, coupleId);
  const story = game?.current_story_id === undefined ? null : await getByUuid(ctx, "story_chain_stories", game.current_story_id);
  if (!game || !story || story.couple_id !== coupleId || story.game_id !== game.id) return false;
  const legacy = ((story.opening_id !== undefined || story.opening_text !== undefined) && story.opening_revision === undefined) ||
    story.lines.some((line) => line.revision === undefined) || (story.title !== undefined && story.title_revision === undefined);
  return legacy && detachStory(ctx, game, now);
}

/** A figure the next encrypted part would be refused for is set aside unfinished, as after key loss. */
async function retireFigure(ctx: WriterCtx, coupleId: string, now: string) {
  const game = await getCorpseGame(ctx, coupleId);
  if (!game?.figure_id) return false;
  try {
    await requireProtectedParts(ctx, game.figure_id, game.part_index);
    return false;
  } catch {
    return detachFigure(ctx, game, now);
  }
}

/**
 * A legacy round can't take an encrypted move. With nothing hidden it turns encrypted in place, as
 * the next move would. With a hide it restarts as `ensure_piccante_game` does, or as a rematch once
 * finished, so wins stay and an unfinished hide never becomes a result. The finished round's result
 * row keeps every hide for import, and a legacy result no phone can open stops waiting to be seen.
 */
async function retirePiccante(ctx: WriterCtx, coupleId: string, now: string) {
  const latest = await ctx.db.query("piccante_results")
    .withIndex("by_couple_id_game_number", q => q.eq("couple_id", coupleId)).order("desc").first();
  let retired = false;
  if (latest && !latest.state.sealed) {
    const seen = new Set([...latest.seen_by_user_ids, latest.state.starter_user_id, latest.state.partner_user_id]);
    if (seen.size > latest.seen_by_user_ids.length) {
      await ctx.db.patch(latest._id, { seen_by_user_ids: [...seen] });
      retired = true;
    }
  }
  const game = await getPiccanteGame(ctx, coupleId);
  if (!game || game.state.sealed) return retired;
  const { starter_user_id: starter, partner_user_id: partner, game_number: number, phase } = game.state;
  if (phase !== "finished" && !hasLegacySecrets(game.state)) {
    await ctx.db.patch(game._id, { state: { ...game.state, sealed: true }, version: game.version + 1, updated_at: now });
    return true;
  }
  await preservePiccanteRound(ctx, game, now);
  const state = phase === "finished"
    ? newPiccanteState(partner, starter, number + 1, now, true)
    : newPiccanteState(starter, partner, number + 1, now, true);
  await ctx.db.patch(game._id, { state, version: game.version + 1,
    turn_started_at: now, turn_reminder_sent_at: undefined, updated_at: now });
  return true;
}
