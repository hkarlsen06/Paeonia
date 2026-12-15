import { sealedHeader } from "./encryption";

// One game item is what the phone opens as a unit: a round, a Mind Meld game, a story, a creature,
// a Piccante view or a favorite. While any part of it is still an unimported legacy value, the
// whole item goes out as `legacy_withheld: true`, with its ids, order, players, state, scores and
// seen marks, and without any text, choice, place, description or media id.

type Row = Record<string, unknown>;

function record(value: unknown): value is Row {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function rows(value: unknown, project: (row: Row) => Row): unknown {
  return Array.isArray(value) ? value.map(row => record(row) ? project(row) : row) : value;
}

/** One nested item or list of items. A missing or null one stays as it is. */
function at(value: Row, key: string, project: (row: Row) => Row): Row {
  const item = value[key];
  if (record(item)) return { ...value, [key]: project(item) };
  return Array.isArray(item) ? { ...value, [key]: rows(item, project) } : value;
}

const present = (value: unknown) => value !== null && value !== undefined;

function cleared(row: Row, empty: string[], absent: string[] = [], lists: string[] = []): Row {
  const output: Row = { ...row };
  for (const field of empty) if (field in output) output[field] = null;
  for (const field of absent) delete output[field];
  for (const field of lists) if (field in output) output[field] = [];
  return output;
}

function withheld(row: Row, empty: string[], absent: string[] = [], lists: string[] = []): Row {
  return { ...cleared(row, empty, absent, lists), legacy_withheld: true };
}

/** A field without its own revision column. A legacy string can begin with "p1." too. */
function sealedAs(value: unknown, kind: string, object: unknown, audience?: string) {
  if (typeof value !== "string" || !value.startsWith("p1.")) return false;
  try {
    const header = sealedHeader(value);
    return header.kind === kind && header.object === object && (audience === undefined || header.audience === audience);
  } catch {
    return false;
  }
}

/** Game media descriptions are bound to the round or part, gated until the reveal. */
const oldDescription = (value: unknown, object: unknown) =>
  present(value) && !sealedAs(value, "media_description", object, "g");

// --- Draw & Guess ------------------------------------------------------------

function drawRound(row: Row): Row {
  const oldGuess = (guess: unknown) => record(guess) && present(guess.text);
  const legacy = (present(row.word) && !present(row.sealed_word)) ||
    (Array.isArray(row.attempts) && row.attempts.some(oldGuess)) ||
    (Array.isArray(row.sealed_guesses) && row.sealed_guesses.some(oldGuess)) ||
    (Array.isArray(row.guesses) && row.guesses.length > 0) ||
    oldDescription(row.drawing_accessibility_text, row.id);
  if (!legacy) return row;
  return withheld(row, ["word", "drawing_accessibility_text", "drawing_media_asset_id"],
    ["sealed_word", "sealed_guesses"], ["attempts", "guesses"]);
}

function drawRecords(row: Row): Row {
  return present(row.fastest_solve_word) ? { ...row, fastest_solve_word: null } : row;
}

// --- Mind Meld -----------------------------------------------------------------

function meldGame(game: Row): Row {
  const legacy = Array.isArray(game.rounds) && game.rounds.some((round: unknown) => record(round) &&
    ((present(round.my_word) && !present(round.my_word_revision)) ||
     (present(round.partner_word) && !present(round.partner_word_revision))));
  if (!legacy) return game;
  return { ...withheld(game, []), rounds: rows(game.rounds, round =>
    cleared(round, ["my_word", "partner_word"], ["my_word_revision", "partner_word_revision"])) };
}

// --- Consensio -----------------------------------------------------------------

const topicFields = ["topic_id", "language", "subject", "left_end", "right_end", "spot", "guess"];

function consensioRound(row: Row): Row {
  if (!topicFields.some(field => present(row[field]))) return row;
  return withheld(row, topicFields, ["sealed_topic", "content_revision", "sealed_spot", "sealed_guess", "guess_revision"]);
}

// --- Guess my spot -------------------------------------------------------------

const spotFields = [
  "spot_latitude", "spot_longitude", "place_name", "place_city", "place_country_code", "taken_on",
  "guess_latitude", "guess_longitude",
];

function spotRound(row: Row): Row {
  if (!spotFields.some(field => present(row[field])) && !oldDescription(row.photo_accessibility_text, row.id)) return row;
  return withheld(row, [...spotFields, "photo_media_asset_id", "photo_width", "photo_height", "photo_accessibility_text"],
    ["sealed_spot", "spot_revision", "sealed_guess", "guess_revision"]);
}

// --- Piccante ------------------------------------------------------------------

/** A sealed round has `sealed` and null plain fields. An unsealed one is legacy once anyone has hidden,
 * and every finished round has. That includes a result still masked as `biting` for this reader.
 * Bites are public moves and stay. */
function piccanteView(view: Row): Row {
  if (present(view.sealed)) return view;
  const legacy = present(view.finished_at) || view.partner_hidden === true ||
    present(view.my_chili) || present(view.my_note) || present(view.my_sniff) ||
    (Array.isArray(view.chilis) && view.chilis.length > 0);
  return legacy ? withheld(view, ["my_chili", "my_note", "my_sniff"], [], ["chilis"]) : view;
}

function piccanteEnvelope(value: Row): Row {
  return at(at(value, "game", piccanteView), "unseen_result", piccanteView);
}

// --- Story Chain ---------------------------------------------------------------

function story(row: Row): Row {
  const oldLine = (line: unknown) => record(line) && !present(line.revision) &&
    (present(line.text) || present(line.dare_word));
  const legacy = (!present(row.opening_revision) && (present(row.opening_id) || present(row.opening_text))) ||
    (!present(row.title_revision) && present(row.title)) ||
    (Array.isArray(row.lines) && row.lines.some(oldLine));
  if (!legacy) return row;
  // The skeleton keeps whose turn it is and how long the story is.
  return { ...withheld(row, ["opening_id", "opening_text", "title"], ["opening_revision", "title_revision"]),
    lines: rows(row.lines, line => ({
      id: line.id, number: line.number, author_user_id: line.author_user_id, text: null, dare_word: null,
      created_at: line.created_at,
    })) };
}

/** A history entry. Its `title` and `first_line` are "" when there is none, and a sealed pair comes
 * with `title_revision` and `first_line_revision`. */
function storySummary(row: Row): Row {
  // The history query coalesces an absent title or opening to an empty
  // string. Neither field has an authenticated empty value on a finished story.
  const legacy = !present(row.title_revision) || !present(row.first_line_revision);
  if (!legacy) return row;
  return withheld(row, ["title", "first_line"],
    ["title_revision", "titled_by_user_id", "first_line_id", "first_line_revision", "first_line_author_id"]);
}

// --- Exquisite corpse ----------------------------------------------------------

function figure(row: Row): Row {
  const oldPart = (part: unknown) => record(part) &&
    ((present(part.idea) && !present(part.idea_revision)) || oldDescription(part.drawing_accessibility_text, part.id));
  const legacy = (present(row.name) && !sealedAs(row.name, "creature_name", row.id)) ||
    (Array.isArray(row.parts) && row.parts.some(oldPart));
  if (!legacy) return row;
  return { ...withheld(row, ["name"]), parts: rows(row.parts, part =>
    cleared(part, ["idea", "drawing_accessibility_text", "drawing_media_asset_id", "strip_media_asset_id"],
      ["idea_revision"])) };
}

function figureName(row: Row): Row {
  return present(row.name) && !sealedAs(row.name, "creature_name", row.figure_id) ? withheld(row, ["name"]) : row;
}

// --- Board games ---------------------------------------------------------------

/** The phone already shows no stake for a legacy one, so this needs no marker. */
function stake(row: Row): Row {
  return present(row.stake) && !present(row.stake_revision) ? { ...row, stake: null, stake_revision: null } : row;
}

function boardGame(row: Row): Row {
  return at(stake(row), "previous", stake);
}

function marks(value: Row): Row {
  const mark = (key: string) => record(value[key]) && !present(value[key].drawing_revision) ? { [key]: null } : {};
  return { ...value, ...mark("mine"), ...mark("partner") };
}

// --- Shared --------------------------------------------------------------------

function favorite(row: Row): Row {
  const summary = row.summary;
  if (!record(summary)) return row;
  const legacy = row.kind === "game_round" ? present(summary.title) && !present(summary.sealed_title)
    : row.kind === "corpse_figure" ? present(summary.title) && !sealedAs(summary.title, "creature_name", row.target_id)
    : row.kind === "story_chain_story" ? !present(summary.title_revision)
    : false;
  return legacy ? {
    ...row, summary: withheld(summary, ["title"], ["sealed_title", "title_round_id", "title_author", "title_revision"]),
  } : row;
}

const boardKinds = new Set(["connect_four", "dots_and_boxes", "ultimate_tic_tac_toe", "ludo"]);

function conversation(value: Row): Row {
  const result = value.result;
  if (!record(result)) return value;
  switch (value.kind) {
    case "draw_and_guess": {
      const round = drawRound(result);
      return { ...value, result: round, ...("guesses" in value && round.legacy_withheld === true && { guesses: [] }) };
    }
    case "mind_meld": return { ...value, result: meldGame(result) };
    case "consensio": return { ...value, result: consensioRound(result) };
    case "guess_my_spot": return { ...value, result: spotRound(result) };
    case "story_chain": return { ...value, result: story(result) };
    case "exquisite_corpse": return { ...value, result: figure(result) };
    case "piccante": return { ...value, result: piccanteView(result) };
    default: return boardKinds.has(value.kind as string) ? { ...value, result: stake(result) } : value;
  }
}

/** Run only for a protected reader, after membership, release rules and the hidden states of
 * every game. Never touch the source, export or owner import. Running it twice changes nothing. */
export function withholdLegacyGameContent(path: string, value: unknown): unknown {
  if (path === "favorites:get_favorite_summaries") return rows(value, favorite);
  if (!record(value)) return value;
  switch (path) {
    case "drawAndGuess:get_draw_and_guess":
      return at(at(value, "current_round", drawRound), "recent_rounds", drawRound);
    case "drawAndGuess:get_draw_and_guess_history": return at(value, "rounds", drawRound);
    case "drawAndGuess:get_draw_and_guess_history_round": return drawRound(value);
    case "drawAndGuess:get_draw_and_guess_records": return at(value, "partners", drawRecords);
    case "mindMeld:get_mind_meld": return at(at(value, "current", meldGame), "previous", meldGame);
    case "mindMeld:get_mind_meld_history": return at(value, "games", meldGame);
    case "consensio:get_consensio": return at(at(value, "current_round", consensioRound), "previous_round", consensioRound);
    case "consensio:get_consensio_history": return at(value, "rounds", consensioRound);
    case "consensio:place_consensio_spot":
    case "consensio:guess_consensio_spot": return consensioRound(value);
    case "guessMySpot:get_guess_my_spot": return at(at(value, "current_round", spotRound), "previous_round", spotRound);
    case "guessMySpot:get_guess_my_spot_history": return at(value, "rounds", spotRound);
    case "guessMySpot:send_guess_my_spot_photo":
    case "guessMySpot:submit_guess_my_spot_guess":
    case "guessMySpot:score_guess_my_spot_round": return spotRound(value);
    case "piccante:get_piccante_result": return piccanteView(value);
    case "piccante:get_piccante":
    case "piccante:ensure_piccante_game":
    case "piccante:choose_piccante_size":
    case "piccante:hide_piccante_chili":
    case "piccante:sniff_piccante_chocolate":
    case "piccante:bite_piccante_chocolate":
    case "piccante:resolve_piccante_bite":
    case "piccante:mark_piccante_result_seen":
    case "piccante:start_piccante_rematch": return piccanteEnvelope(value);
    case "storyChain:get_story_chain": return at(at(value, "current_story", story), "previous_story", story);
    case "storyChain:get_story_chain_history": return at(value, "stories", storySummary);
    case "storyChain:get_story_chain_story": return story(value);
    case "exquisiteCorpse:get_exquisite_corpse":
      return at(at(value, "current_figure", figure), "recent_figures", figure);
    case "exquisiteCorpse:get_exquisite_corpse_history": return at(value, "figures", figure);
    case "exquisiteCorpse:get_exquisite_corpse_figure": return figure(value);
    case "exquisiteCorpse:mark_exquisite_corpse_reveal_seen": return figureName(value);
    case "boardGames:get_board_games": return at(value, "games", boardGame);
    case "boardGames:get_board_game_history": return at(value, "games", stake);
    case "boardGames:get_board_game_marks": return marks(value);
    case "boardGames:ensure_board_game":
    case "boardGames:make_move":
    case "boardGames:start_rematch": return boardGame(value);
    case "gameConversations:get_game_conversation": return conversation(value);
    default: return value;
  }
}
