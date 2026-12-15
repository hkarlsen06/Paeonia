import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { canAccessCoupleContent, getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import {
  catalogTopic,
  drawTopicChoices,
  getCoupleGame,
  isGuessed,
  isSpot,
  markTopicUsed,
  newestRounds,
  normalizeTopicText,
  OWN_TOPIC_MESSAGES,
  patchGame,
  pointsFor,
  RESULT_PUSH_DELAY_MS,
  SEALED_SPOT_BYTES,
  SEALED_TOPIC_BYTES,
  SPOT_ON_DISTANCE,
  spotTableDistance,
  validateOwnTopic,
  validSpotTable,
  type ConsensioGame,
  type ConsensioRound,
  type TopicChoice,
} from "./lib/consensio";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { encryptionRequired, refuseEncryption, requireSealed } from "./lib/encryption";
import type { ReaderCtx } from "./lib/db";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { fail, uniqueViolation } from "./lib/errors";
import { dataEpoch, enqueueGamePush, requireGameSettings, requirePartnerId } from "./lib/games";
import { newUuid, uuidArg } from "./lib/ids";
import { applyCoupleActivity } from "./lib/streaks";
import { addMs, nowIso } from "./lib/time";
import type { GameLanguage } from "./lib/gameWords";
import { gameLanguage } from "./lib/validators";

// Consensio. The rules and decisions are in docs/games/consensio.md. The tables, the scoring, the
// topics, and the hooks the shared games code calls are in lib/consensio.ts.

/** The most rounds one history page returns. */
const MAX_HISTORY_PAGE = 50;

const nullableString = v.optional(v.union(v.null(), v.string()));

// --- Lookups ----------------------------------------------------------------

async function requireRound(ctx: ReaderCtx, userId: string, roundId: string): Promise<{ round: ConsensioRound; game: ConsensioGame }> {
  const round = await getByUuid(ctx, "consensio_rounds", roundId);
  const game = round ? await getByUuid(ctx, "consensio_games", round.game_id) : null;
  if (!round || round.retired_at || !game || !(await canAccessCoupleContent(ctx, userId, round.couple_id))) {
    return fail("42501", "active entitled game access is required");
  }
  return { round, game };
}

// --- Reads ------------------------------------------------------------------

/**
 * The real spot, legacy or sealed, goes to the placer, and to the guesser only once the round has a
 * guess. A sealed round has null `subject`, `left_end`, `right_end`, `spot` and `guess` and carries
 * the envelopes with their revisions instead. The spot table never leaves the server.
 */
function roundJson(round: Omit<ConsensioRound, "_id" | "_creationTime">, userId: string) {
  const isPlacer = round.placer_user_id === userId;
  const showSpot = isGuessed(round) || isPlacer;
  const sealed = round.sealed_topic === undefined
    ? {}
    : {
        sealed_topic: round.sealed_topic,
        content_revision: round.content_revision ?? null,
        sealed_spot: showSpot ? round.sealed_spot ?? null : null,
        sealed_guess: round.sealed_guess ?? null,
        guess_revision: round.guess_revision ?? null,
      };
  return {
    id: round.id,
    round_number: round.round_number,
    placer_user_id: round.placer_user_id,
    guesser_user_id: round.guesser_user_id,
    topic_id: round.topic_id ?? null,
    language: round.language ?? null,
    subject: round.subject ?? null,
    left_end: round.left_end ?? null,
    right_end: round.right_end ?? null,
    spot: showSpot ? round.spot ?? null : null,
    placed_at: round.placed_at,
    guess: round.guess ?? null,
    distance: round.distance ?? null,
    points: round.points ?? null,
    guessed_at: round.guessed_at ?? null,
    my_reveal_seen_at: (isPlacer ? round.placer_reveal_seen_at : round.guesser_reveal_seen_at) ?? null,
    ...sealed,
  };
}

/**
 * Everything the Consensio screen shows, for the caller. Subscribe to it. It does not read the clock.
 *
 * Result: `{ user_id, partner_user_id, couple_id, data_epoch, game, current_round, previous_round }`.
 * `game` is null before the first game. `choices` holds the next placer's three topics and is empty
 * for the other partner. `current_round` is the newest round and `previous_round` the one before it,
 * so the phone can show a reveal the caller has not seen while the next round is already placed.
 */
export const get_consensio = readerQuery("consensio:get_consensio", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id ?? null;
    const game = await getCoupleGame(ctx, coupleId);
    const [current, previous] = game ? await newestRounds(ctx, game.id, 2) : [];
    return {
      user_id: userId,
      partner_user_id: partnerId,
      couple_id: coupleId,
      data_epoch: dataEpoch(),
      game: game
        ? {
            id: game.id,
            turn_user_id: game.turn_user_id,
            turn_started_at: game.turn_started_at,
            choices: game.turn_user_id === userId ? game.choices : [],
            shared_points: game.shared_points,
            round_count: game.round_count,
            version: game.version,
            created_by_user_id: game.created_by_user_id,
            created_at: game.created_at,
            updated_at: game.updated_at,
          }
        : null,
      current_round: current ? roundJson(current, userId) : null,
      previous_round: previous ? roundJson(previous, userId) : null,
    };
  },
});

/**
 * The couple's guessed rounds, newest first, and the records. `p_before_round_number` is the cursor,
 * and `next_before_round_number` is null on the last page. The limit is capped at 50.
 *
 * Result: `{ rounds, next_before_round_number, records }`. `records` is `{ shared_points, mine,
 * partner }`, each `{ guesses, spot_ons, average_distance }` for that partner as the guesser, with
 * the average rounded to a whole number and null before their first guess.
 * ponytail: the records read every round of the couple. A couple plays a few rounds a day, so a year
 * is about a thousand small rows. Keep running totals on the game row if this gets slow.
 */
export const get_consensio_history = readerQuery("consensio:get_consensio_history", {
  args: { p_before_round_number: v.optional(v.union(v.null(), v.number())), p_limit: v.number() },
  handler: readConsensioHistory,
});

export async function readConsensioHistory(
  ctx: ReaderCtx, args: { p_before_round_number?: number | null; p_limit: number },
) {
  const userId = await requireUserId(ctx);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  if (!Number.isFinite(args.p_limit) || args.p_limit < 1) fail("23514", "limit must be 1 or more");
  const before = args.p_before_round_number ?? Number.MAX_SAFE_INTEGER;
  if (Number.isNaN(before)) fail("23514", "round number cursor must be a number");
  const limit = Math.min(Math.floor(args.p_limit), MAX_HISTORY_PAGE);

  const game = await getCoupleGame(ctx, coupleId);
  if (!game) {
    const none = { guesses: 0, spot_ons: 0, average_distance: null };
    return { rounds: [], next_before_round_number: null, records: { shared_points: 0, mine: none, partner: none } };
  }
  const all = await ctx.db
    .query("consensio_rounds")
    .withIndex("by_game_id_round_number", (q) => q.eq("game_id", game.id))
    .order("desc")
    .collect();
  const guessed = all.filter(round => !round.retired_at && isGuessed(round));
  const page = guessed.filter((round) => round.round_number < before);

  const records = (guesserId: string) => {
    const mine = guessed.filter((round) => round.guesser_user_id === guesserId);
    const total = mine.reduce((sum, round) => sum + (round.distance ?? 0), 0);
    return {
      guesses: mine.length,
      spot_ons: mine.filter((round) => (round.distance ?? Infinity) <= SPOT_ON_DISTANCE).length,
      average_distance: mine.length > 0 ? Math.round(total / mine.length) : null,
    };
  };
  const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id ?? "";
  const rounds = page.slice(0, limit).map((round) => roundJson(round, userId));
  return {
    rounds,
    next_before_round_number: page.length > limit ? rounds[rounds.length - 1].round_number : null,
    records: { shared_points: game.shared_points, mine: records(userId), partner: records(partnerId) },
  };
}

// --- The game ---------------------------------------------------------------

/** Makes the couple's game if there is none, with the caller placing first. Returns the game either way. */
export const ensure_consensio_game = readerMutation("consensio:ensure_consensio_game", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const existing = await getCoupleGame(ctx, coupleId);
    if (existing) return { game_id: existing.id, created: false };

    await requirePartnerId(ctx, coupleId, userId);
    const settings = await requireGameSettings(ctx, coupleId);
    const id = newUuid();
    const now = nowIso();
    await ctx.db.insert("consensio_games", {
      id,
      couple_id: coupleId,
      turn_user_id: userId,
      turn_started_at: now,
      choices: await drawTopicChoices(ctx, coupleId, settings.language),
      shared_points: 0,
      round_count: 0,
      version: 1,
      created_by_user_id: userId,
      created_at: now,
      updated_at: now,
    });
    return { game_id: id, created: true };
  },
});

type Placement =
  | { sealed: false; topic: TopicChoice | { subject: string; left_end: string; right_end: string }; spot: number; request: unknown[] }
  | { sealed: true; sealed_topic: string; sealed_spot: string; content_revision: string; spot_table: string[]; request: unknown[] };

type PlaceArgs = {
  p_round_id: string;
  p_topic_id?: string | null;
  p_topic_language?: GameLanguage | null;
  p_subject?: string | null;
  p_left_end?: string | null;
  p_right_end?: string | null;
  p_spot?: number;
  p_sealed_topic?: string;
  p_sealed_spot?: string;
  p_spot_table?: string[];
  p_round_number: number;
  p_client_operation_id: string;
};

/**
 * What a placement carries. Legacy names a catalog topic or the caller's own and the plain spot.
 * Sealed carries only envelopes and the spot table, checked before the operation is looked up. A
 * sealed placement names no catalog topic, so the server can't tell which of the three was picked.
 */
async function placement(ctx: ReaderCtx, userId: string, coupleId: string, roundId: string, args: PlaceArgs): Promise<Placement> {
  const sealed = args.p_sealed_topic !== undefined || args.p_sealed_spot !== undefined || (await encryptionRequired(ctx, userId));
  if (sealed) {
    const plain = [args.p_topic_id, args.p_topic_language, args.p_subject, args.p_left_end, args.p_right_end, args.p_spot];
    const table = args.p_spot_table;
    if (plain.some((value) => value !== undefined && value !== null) || !table || !validSpotTable(table)) return refuseEncryption();
    const revision = uuidArg(args.p_client_operation_id);
    const expect = { userId, coupleId, object: roundId, revision };
    const topic = await requireSealed(ctx, args.p_sealed_topic ?? "", { ...expect, kind: "consensio_topic", audience: "s", maxBytes: SEALED_TOPIC_BYTES });
    const spot = await requireSealed(ctx, args.p_sealed_spot ?? "", { ...expect, kind: "consensio_spot", audience: "g", maxBytes: SEALED_SPOT_BYTES });
    if (topic.size !== SEALED_TOPIC_BYTES || spot.size !== SEALED_SPOT_BYTES || topic.device !== spot.device) return refuseEncryption();
    return {
      sealed: true,
      sealed_topic: args.p_sealed_topic!,
      sealed_spot: args.p_sealed_spot!,
      content_revision: revision,
      spot_table: table,
      request: ["place_consensio_spot", roundId, args.p_sealed_topic, args.p_sealed_spot, table, args.p_round_number],
    };
  }

  const spot = args.p_spot ?? NaN;
  if (!isSpot(spot)) fail("23514", "spot must be a whole number from 0 to 100");
  // The request names a catalog topic by id, so an edit of the catalog never changes a retry.
  if (args.p_topic_id) {
    const found = args.p_topic_language ? catalogTopic(args.p_topic_language, args.p_topic_id) : null;
    return {
      sealed: false,
      topic: found ?? fail("23514", "topic is not available"),
      spot,
      request: ["place_consensio_spot", roundId, args.p_topic_id, args.p_topic_language ?? "", spot, args.p_round_number],
    };
  }
  const own = {
    subject: normalizeTopicText(args.p_subject ?? ""),
    left_end: normalizeTopicText(args.p_left_end ?? ""),
    right_end: normalizeTopicText(args.p_right_end ?? ""),
  };
  const problem = validateOwnTopic(own.subject, own.left_end, own.right_end);
  if (problem) fail("23514", OWN_TOPIC_MESSAGES[problem]);
  return {
    sealed: false,
    topic: own,
    spot,
    request: ["place_consensio_spot", roundId, own.subject, own.left_end, own.right_end, spot, args.p_round_number],
  };
}

/**
 * Places the caller's marker on a new round. The topic is a catalog topic (`p_topic_id` with
 * `p_topic_language`, any topic of that catalog) or the caller's own (`p_subject`, `p_left_end`,
 * `p_right_end`). An encrypting couple sends `p_sealed_topic`, `p_sealed_spot` and `p_spot_table`
 * instead, and all three dealt topics count as used. `p_round_number` is the round it makes, and a
 * placement for a turn that already moved on is refused. The partner guesses next and gets three
 * topics for their own next placement. Counts toward the streak. Queues the turn push, or one push
 * for the guess and this placement when the caller guessed the partner's marker less than 5 minutes ago.
 *
 * Result: the new round as `get_consensio` shows it to the caller.
 */
export const place_consensio_spot = readerMutation("consensio:place_consensio_spot", {
  args: {
    p_round_id: v.string(),
    p_topic_id: nullableString,
    p_topic_language: v.optional(v.union(v.null(), gameLanguage)),
    p_subject: nullableString,
    p_left_end: nullableString,
    p_right_end: nullableString,
    p_spot: v.optional(v.number()),
    p_sealed_topic: v.optional(v.string()),
    p_sealed_spot: v.optional(v.string()),
    p_spot_table: v.optional(v.array(v.string())),
    /** The round number this placement makes, so one queued on another phone can't land in a later turn. */
    p_round_number: v.number(),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    // Before the replay check too, so a replay never answers someone who lost access.
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const placed = await placement(ctx, userId, coupleId, roundId, args);

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, { kind: "place_consensio_spot", scope: "games", request: placed.request }),
      async () => {
        const game = await getCoupleGame(ctx, coupleId);
        if (!game) return fail("23514", "the game has not started");
        if (game.turn_user_id !== userId) fail("23514", "it isn't your turn");
        const [newest] = await newestRounds(ctx, game.id, 1);
        if (newest && !isGuessed(newest)) fail("23514", "it isn't your turn");
        if (args.p_round_number !== game.round_count + 1) fail("23514", "this turn already moved on");
        if (await getByUuid(ctx, "consensio_rounds", roundId)) uniqueViolation("consensio_rounds_pkey");
        const partnerId = await requirePartnerId(ctx, coupleId, userId);
        const settings = await requireGameSettings(ctx, coupleId);

        const now = nowIso();
        const content = placed.sealed
          ? {
              sealed_topic: placed.sealed_topic,
              sealed_spot: placed.sealed_spot,
              content_revision: placed.content_revision,
              spot_table: placed.spot_table,
            }
          : {
              ...("topic_id" in placed.topic ? { topic_id: placed.topic.topic_id, language: placed.topic.language } : {}),
              subject: placed.topic.subject,
              left_end: placed.topic.left_end,
              right_end: placed.topic.right_end,
              spot: placed.spot,
            };
        const round = {
          id: roundId,
          game_id: game.id,
          couple_id: coupleId,
          round_number: game.round_count + 1,
          placer_user_id: userId,
          guesser_user_id: partnerId,
          ...content,
          placed_at: now,
          created_at: now,
          updated_at: now,
        };
        await ctx.db.insert("consensio_rounds", round);
        if (placed.sealed) {
          for (const choice of game.choices) await markTopicUsed(ctx, coupleId, choice.language, choice.topic_id);
        } else if ("topic_id" in placed.topic) {
          await markTopicUsed(ctx, coupleId, placed.topic.language, placed.topic.topic_id);
        }
        await patchGame(ctx, game, {
          turn_user_id: partnerId,
          turn_started_at: now,
          turn_reminder_sent_at: undefined,
          choices: await drawTopicChoices(ctx, coupleId, settings.language),
          round_count: round.round_number,
        });

        // The partner's round this caller guessed just now still waits on its delayed result push,
        // which drops once this round exists. Name both in this one push.
        const justGuessed =
          newest !== undefined &&
          newest.guessed_at !== undefined &&
          newest.placer_reveal_seen_at === undefined &&
          newest.guessed_at >= addMs(now, -RESULT_PUSH_DELAY_MS);
        await enqueueGamePush(ctx, {
          kind: "game_turn_ready",
          game_kind: "consensio",
          couple_id: coupleId,
          game_id: game.id,
          round_id: roundId,
          actor_user_id: userId,
          recipient_user_id: partnerId,
          dedupe_key: `game_turn_ready:${roundId}`,
          skipIfPresent: true,
          ...(justGuessed ? { step: "guessed" } : {}),
        });
        await applyCoupleActivity(ctx, {
          couple_id: coupleId,
          user_id: userId,
          couple_day_id: await getOrCreateCoupleDayAt(ctx, coupleId, now),
          activity_kind: "game_turn_completed",
          occurred_at: now,
          dedupe_key: `game_turn_completed:${roundId}:${userId}`,
          metadata: { game_id: game.id, round_id: roundId, kind: "consensio" },
        });
        return roundJson(round, userId);
      },
    );
  },
});

type GuessArgs = { p_guess?: number; p_sealed_guess?: string; p_guess_key?: string; p_client_operation_id: string };

/** What a guess carries: the plain number, or its envelope and the key that unlocks one spot table entry. */
async function guessInput(ctx: ReaderCtx, userId: string, round: ConsensioRound, args: GuessArgs) {
  const sealed = args.p_sealed_guess !== undefined || args.p_guess_key !== undefined || (await encryptionRequired(ctx, userId));
  if (!sealed) {
    const guess = args.p_guess ?? NaN;
    if (!isSpot(guess)) fail("23514", "guess must be a whole number from 0 to 100");
    return { sealed: false as const, guess, request: ["guess_consensio_spot", round.id, guess] };
  }
  if (args.p_guess !== undefined || !args.p_guess_key || !/^[0-9a-f]{64}$/.test(args.p_guess_key)) return refuseEncryption();
  const revision = uuidArg(args.p_client_operation_id);
  const header = await requireSealed(ctx, args.p_sealed_guess ?? "", {
    userId, coupleId: round.couple_id, kind: "consensio_guess", object: round.id, revision, audience: "s", maxBytes: SEALED_SPOT_BYTES,
  });
  if (header.size !== SEALED_SPOT_BYTES) return refuseEncryption();
  const key = args.p_guess_key;
  return {
    sealed: true as const,
    sealed_guess: args.p_sealed_guess!,
    guess_revision: revision,
    key,
    request: ["guess_consensio_spot", round.id, args.p_sealed_guess, key],
  };
}

/**
 * The caller's guess for a round that waits for it. Scores it, adds the points to the shared total,
 * and starts the caller's turn to place. Queues the result push 5 minutes ahead, so a placement in
 * that time sends one push for both. An encrypting couple sends `p_sealed_guess` and `p_guess_key`,
 * which unlocks the distance of this one guess from the round's spot table. The table goes away.
 *
 * Result: the guessed round with the real spot.
 */
export const guess_consensio_spot = readerMutation("consensio:guess_consensio_spot", {
  args: {
    p_round_id: v.string(),
    p_guess: v.optional(v.number()),
    p_sealed_guess: v.optional(v.string()),
    p_guess_key: v.optional(v.string()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    // Before the replay check too, so a replay never hands the spot to someone who lost access.
    const { round, game } = await requireRound(ctx, userId, roundId);
    const input = await guessInput(ctx, userId, round, args);

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, { kind: "guess_consensio_spot", scope: "games", request: input.request }),
      async () => {
        if (round.guesser_user_id !== userId) fail("42501", "only the guesser can guess this round");
        if (isGuessed(round)) fail("23514", "this round already has a guess");

        let patch: Partial<ConsensioRound> & { distance: number; points: number; guessed_at: string };
        const now = nowIso();
        if (input.sealed) {
          // A legacy round can't be scored against a sealed guess. Enrollment takes it back.
          if (round.spot_table === undefined) return refuseEncryption();
          const distance = spotTableDistance(round.spot_table, input.key) ?? refuseEncryption();
          patch = {
            sealed_guess: input.sealed_guess,
            guess_revision: input.guess_revision,
            spot_table: undefined,
            distance,
            points: pointsFor(distance),
            guessed_at: now,
          };
        } else {
          if (round.spot === undefined) return refuseEncryption();
          const distance = Math.abs(input.guess - round.spot);
          patch = { guess: input.guess, distance, points: pointsFor(distance), guessed_at: now };
        }
        await ctx.db.patch(round._id, withUpdatedAt(patch));
        await patchGame(ctx, game, {
          shared_points: game.shared_points + patch.points,
          turn_started_at: now,
          turn_reminder_sent_at: undefined,
        });
        await enqueueGamePush(ctx, {
          kind: "game_result",
          game_kind: "consensio",
          couple_id: round.couple_id,
          game_id: game.id,
          round_id: round.id,
          actor_user_id: userId,
          recipient_user_id: round.placer_user_id,
          dedupe_key: `game_result:${round.id}`,
          skipIfPresent: true,
          delay_ms: RESULT_PUSH_DELAY_MS,
        });
        return roundJson({ ...round, ...patch }, userId);
      },
    );
  },
});

/** Keeps the first time the caller saw a guessed round's reveal. Safe to repeat. Result: `{ round_id, reveal_seen_at }`. */
export const mark_consensio_reveal_seen = readerMutation("consensio:mark_consensio_reveal_seen", {
  args: { p_round_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const { round, game } = await requireRound(ctx, userId, uuidArg(args.p_round_id));
    if (!isGuessed(round)) fail("23514", "the round has no guess yet");
    const field = round.placer_user_id === userId ? "placer_reveal_seen_at" : "guesser_reveal_seen_at";
    const seen = round[field];
    if (seen !== undefined) return { round_id: round.id, reveal_seen_at: seen };

    const now = nowIso();
    await ctx.db.patch(round._id, withUpdatedAt({ [field]: now }));
    await patchGame(ctx, game);
    return { round_id: round.id, reveal_seen_at: now };
  },
});
