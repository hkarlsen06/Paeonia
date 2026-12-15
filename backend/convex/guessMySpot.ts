import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { internalQuery } from "./_generated/server";
import { mutation } from "./lib/functions";
import { canAccessCoupleContent, getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import type { ReaderCtx } from "./lib/db";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { encryptionRequired, refuseEncryption } from "./lib/encryption";
import { fail, uniqueViolation } from "./lib/errors";
import { dataEpoch, enqueueGamePush, requirePartnerId } from "./lib/games";
import {
  coordinateArg,
  countryCodeArg,
  getCoupleGame,
  haversineMeters,
  isGuessed,
  isTakenOn,
  newestRounds,
  patchGame,
  PLACE_CITY_MAX,
  placeNameArg,
  pointsFor,
  RESULT_PUSH_DELAY_MS,
  type Coordinate,
  type GuessMySpotGame,
  type GuessMySpotRound,
} from "./lib/guessMySpot";
import { distanceArg, requireSealedGuess, requireSealedSpot } from "./lib/guessMySpotProtection";
import { roundWithPhoto } from "./lib/gameMediaReferences";
import { requireMediaProtection } from "./lib/mediaEncryption";
import { newUuid, uuidArg } from "./lib/ids";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { applyCoupleActivity } from "./lib/streaks";
import { addMs, nowIso } from "./lib/time";
import { isUsableMediaAsset } from "./lib/mediaAssetState";

// Guess my spot. The rules and decisions are in docs/games/guess-my-spot.md. The tables, the
// scoring, the input rules, and the hooks the shared games code calls are in lib/guessMySpot.ts.

/** The most guessed rounds the history returns. */
const MAX_HISTORY_ROUNDS = 500;

const nullableString = v.optional(v.union(v.null(), v.string()));

// --- Lookups ----------------------------------------------------------------

async function requireRound(ctx: ReaderCtx, userId: string, roundId: string): Promise<{ round: GuessMySpotRound; game: GuessMySpotGame }> {
  const round = await getByUuid(ctx, "guess_my_spot_rounds", roundId);
  const game = round ? await getByUuid(ctx, "guess_my_spot_games", round.game_id) : null;
  if (!round || round.retired_at || !game || !(await canAccessCoupleContent(ctx, userId, round.couple_id))) {
    return fail("42501", "active entitled game access is required");
  }
  return { round, game };
}

function requireCoordinate(latitude: number, longitude: number): Coordinate {
  const coordinate = coordinateArg(latitude, longitude);
  if (coordinate === "latitude") return fail("23514", "latitude must be from -90 to 90");
  if (coordinate === "longitude") return fail("23514", "longitude must be from -180 to 180");
  return coordinate!;
}

// --- Reads ------------------------------------------------------------------

/** The real spot, the place name and the date go to the sender, and to the guesser only once the round has a guess.
 * An encrypted round carries them in `sealed_spot`, and the guess in `sealed_guess`. */
async function roundJson(ctx: ReaderCtx, round: Omit<GuessMySpotRound, "_id" | "_creationTime">, userId: string) {
  const isSender = round.sender_user_id === userId;
  const shows = isSender || isGuessed(round);
  const asset = await getByUuid(ctx, "media_assets", round.photo_media_asset_id);
  // This is an authored scene clue. Hidden place/date fields never supply it. Every caller has
  // checked the caller's access to the round's couple, so only the photo itself is checked here:
  // `canReadMediaAsset` would check that access again for each of up to 500 history rounds.
  const photoReadable = asset !== null &&
    asset.bucket === "couple-media" &&
    asset.couple_id === round.couple_id &&
    asset.owner_user_id === round.sender_user_id &&
    asset.reserved_parent_kind === "guess_my_spot_round" &&
    asset.reserved_parent_id === round.id &&
    asset.upload_finalized_at !== undefined &&
    isUsableMediaAsset(asset);
  const description = photoReadable ? asset.accessibility_text : undefined;
  return {
    id: round.id,
    round_number: round.round_number,
    sender_user_id: round.sender_user_id,
    guesser_user_id: round.guesser_user_id,
    photo_media_asset_id: round.photo_media_asset_id,
    photo_width: round.photo_width ?? null,
    photo_height: round.photo_height ?? null,
    photo_accessibility_text: description ?? null,
    spot_latitude: shows ? round.spot_latitude ?? null : null,
    spot_longitude: shows ? round.spot_longitude ?? null : null,
    sealed_spot: shows ? round.sealed_spot ?? null : null,
    spot_revision: shows ? round.spot_revision ?? null : null,
    place_name: shows ? round.place_name ?? null : null,
    place_city: shows ? round.place_city ?? null : null,
    place_country_code: shows ? round.place_country_code ?? null : null,
    taken_on: shows ? round.taken_on ?? null : null,
    sent_at: round.sent_at,
    guess_latitude: round.guess_latitude ?? null,
    guess_longitude: round.guess_longitude ?? null,
    sealed_guess: round.sealed_guess ?? null,
    guess_revision: round.guess_revision ?? null,
    distance_m: round.distance_m ?? null,
    points: round.points ?? null,
    guessed_at: round.guessed_at ?? null,
    my_reveal_seen_at: (isSender ? round.sender_reveal_seen_at : round.guesser_reveal_seen_at) ?? null,
    /** The same rule `delete_guess_my_spot_round` enforces. */
    can_delete:
      isSender &&
      isGuessed(round) &&
      round.deleted_at === undefined &&
      round.sender_reveal_seen_at !== undefined &&
      round.guesser_reveal_seen_at !== undefined,
  };
}

/**
 * Everything the Guess my spot screen shows, for the caller. Subscribe to it. It does not read the clock.
 *
 * Result: `{ user_id, partner_user_id, couple_id, data_epoch, game, current_round, previous_round }`.
 * `game` is null before the first game. `current_round` is the newest round and `previous_round`
 * the one before it, so the phone can show a reveal the caller has not seen while the next round
 * is already sent.
 */
export const get_guess_my_spot = readerQuery("guessMySpot:get_guess_my_spot", {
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
            shared_points: game.shared_points,
            my_points: game.points_by_user[userId] ?? 0,
            partner_points: partnerId ? (game.points_by_user[partnerId] ?? 0) : 0,
            round_count: game.round_count,
            version: game.version,
            created_by_user_id: game.created_by_user_id,
            created_at: game.created_at,
            updated_at: game.updated_at,
          }
        : null,
      current_round: current ? await roundJson(ctx, current, userId) : null,
      previous_round: previous ? await roundJson(ctx, previous, userId) : null,
    };
  },
});

/**
 * The couple's newest guessed rounds, newest first, for "Our places", and the records.
 *
 * Deleted rounds are left out of `rounds` but still count in the records.
 *
 * Result: `{ rounds, records }`. `records` is `{ shared_points, my_points, partner_points, mine, partner }`, each
 * `{ guesses, closest_m, average_m }` for that partner as the guesser, null before their first guess.
 * ponytail: returns at most 500 rounds with no paging, and the records read every round. A couple
 * plays a few rounds a day. Page by round number and keep running totals on the game row if needed.
 */
export const get_guess_my_spot_history = readerQuery("guessMySpot:get_guess_my_spot_history", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const game = await getCoupleGame(ctx, coupleId);
    const none = { guesses: 0, closest_m: null, average_m: null };
    if (!game) {
      return { rounds: [], records: { shared_points: 0, my_points: 0, partner_points: 0, mine: none, partner: none } };
    }
    const all = await ctx.db
      .query("guess_my_spot_rounds")
      .withIndex("by_game_id_round_number", (q) => q.eq("game_id", game.id))
      .order("desc")
      .collect();
    const guessed = all.filter(round => !round.retired_at && isGuessed(round));
    const records = (guesserId: string) => {
      const distances = guessed.filter((round) => round.guesser_user_id === guesserId && round.distance_m !== undefined).map((round) => round.distance_m!);
      if (distances.length === 0) return none;
      return {
        guesses: distances.length,
        closest_m: Math.min(...distances),
        average_m: Math.round(distances.reduce((sum, value) => sum + value, 0) / distances.length),
      };
    };
    const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id ?? "";
    return {
      rounds: await Promise.all(guessed
        .filter((round) => round.deleted_at === undefined)
        .slice(0, MAX_HISTORY_ROUNDS)
        .map((round) => roundJson(ctx, round, userId))),
      records: {
        shared_points: game.shared_points,
        my_points: game.points_by_user[userId] ?? 0,
        partner_points: game.points_by_user[partnerId] ?? 0,
        mine: records(userId),
        partner: records(partnerId),
      },
    };
  },
});

/** A single result, including rounds older than the map's history limit. */
export const get_finished_round_for_conversation = internalQuery({
  args: { p_round_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { round } = await requireRound(ctx, userId, uuidArg(args.p_round_id));
    if (round.guessed_at === undefined || round.deleted_at !== undefined) return null;
    return roundJson(ctx, round, userId);
  },
});

// --- The game ---------------------------------------------------------------

/** Makes the couple's game if there is none, with the caller sending first. Returns the game either way. */
export const ensure_guess_my_spot_game = readerMutation("guessMySpot:ensure_guess_my_spot_game", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const existing = await getCoupleGame(ctx, coupleId);
    if (existing) return { game_id: existing.id, created: false };

    await requirePartnerId(ctx, coupleId, userId);
    const id = newUuid();
    const now = nowIso();
    await ctx.db.insert("guess_my_spot_games", {
      id,
      couple_id: coupleId,
      turn_user_id: userId,
      turn_started_at: now,
      shared_points: 0,
      points_by_user: {},
      round_count: 0,
      version: 1,
      created_by_user_id: userId,
      created_at: now,
      updated_at: now,
    });
    return { game_id: id, created: true };
  },
});

/**
 * Sends the caller's photo as a new round. The photo is the caller's finalized
 * `guess_my_spot_photo` upload reserved for `p_round_id`. `p_round_number` is the round it makes,
 * and a send for a turn that already moved on is refused. The partner guesses next. Counts toward
 * the streak. Queues the turn push, or one push for the guess and this send when the caller
 * guessed the partner's photo less than a minute ago.
 *
 * Result: the new round as `get_guess_my_spot` shows it to the caller.
 */
export const send_guess_my_spot_photo = readerMutation("guessMySpot:send_guess_my_spot_photo", {
  args: {
    p_round_id: v.string(),
    /** The round number this send makes, so one queued on another phone can't land in a later turn. */
    p_round_number: v.number(),
    p_media_asset_id: v.string(),
    /** An encrypted send replaces the six legacy fields below with this gated envelope. */
    p_sealed_spot: v.optional(v.string()),
    p_latitude: v.optional(v.number()),
    p_longitude: v.optional(v.number()),
    p_place_name: nullableString,
    p_place_city: nullableString,
    /** ISO 3166-1 alpha-2, such as `NO`. */
    p_place_country_code: nullableString,
    /** The day the photo was taken, `YYYY-MM-DD`. */
    p_taken_on: nullableString,
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    const assetId = uuidArg(args.p_media_asset_id);
    // Before the replay check too, so a replay never answers someone who lost access.
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const place = await sendPlace(ctx, args, { userId, coupleId, roundId });
    // A replay answers with the round, so the round's own couple must be the caller's
    // current one. Someone who left and joined another couple gets nothing back.
    const existing = await getByUuid(ctx, "guess_my_spot_rounds", roundId);
    if (existing && existing.couple_id !== coupleId) fail("42501", "active entitled game access is required");

    // The round view holds the spot, and a stored response outlives the round for 30 days.
    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "send_guess_my_spot_photo",
        scope: "games",
        request: ["send_guess_my_spot_photo", roundId, args.p_round_number, assetId, ...place.request],
      }),
      async () => {
        const game = await getCoupleGame(ctx, coupleId);
        if (!game) return fail("23514", "the game has not started");
        if (game.turn_user_id !== userId) fail("23514", "it isn't your turn");
        const [newest] = await newestRounds(ctx, game.id, 1);
        if (newest && !isGuessed(newest)) fail("23514", "it isn't your turn");
        if (args.p_round_number !== game.round_count + 1) fail("23514", "this turn already moved on");
        if (await getByUuid(ctx, "guess_my_spot_rounds", roundId)) uniqueViolation("guess_my_spot_rounds_pkey");

        const asset = await getByUuid(ctx, "media_assets", assetId);
        if (!asset || asset.owner_user_id !== userId || asset.couple_id !== coupleId) {
          return fail("42501", "guess my spot photo is not available");
        }
        if (
          asset.upload_purpose !== "guess_my_spot_photo" ||
          asset.reserved_parent_kind !== "guess_my_spot_round" ||
          asset.reserved_parent_id !== roundId ||
          asset.media_type !== "image" ||
          !isUsableMediaAsset(asset)
        ) {
          return fail("23514", "guess my spot photo is not usable");
        }
        await requireMediaProtection(ctx, userId, asset);
        if (await roundWithPhoto(ctx, assetId)) uniqueViolation("guess_my_spot_rounds_photo_media_asset_id_unique_idx");
        const partnerId = await requirePartnerId(ctx, coupleId, userId);

        const now = nowIso();
        const round = {
          id: roundId,
          game_id: game.id,
          couple_id: coupleId,
          round_number: game.round_count + 1,
          sender_user_id: userId,
          guesser_user_id: partnerId,
          photo_media_asset_id: assetId,
          ...(asset.width !== undefined ? { photo_width: asset.width } : {}),
          ...(asset.height !== undefined ? { photo_height: asset.height } : {}),
          ...place.fields,
          sent_at: now,
          created_at: now,
          updated_at: now,
        };
        await ctx.db.insert("guess_my_spot_rounds", round);
        await patchGame(ctx, game, {
          turn_user_id: partnerId,
          turn_started_at: now,
          turn_reminder_sent_at: undefined,
          round_count: round.round_number,
        });

        // The partner's round this caller guessed just now still waits on its delayed result push,
        // which drops once this round exists. Name both in this one push.
        const justGuessed =
          newest !== undefined &&
          newest.guessed_at !== undefined &&
          newest.sender_reveal_seen_at === undefined &&
          newest.guessed_at >= addMs(now, -RESULT_PUSH_DELAY_MS);
        await enqueueGamePush(ctx, {
          kind: "game_turn_ready",
          game_kind: "guess_my_spot",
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
          metadata: { game_id: game.id, round_id: roundId, kind: "guess_my_spot" },
        });
        return null;
      },
    );
    const sent = await getByUuid(ctx, "guess_my_spot_rounds", roundId);
    if (!sent || sent.couple_id !== coupleId) return fail("42501", "active entitled game access is required");
    return roundJson(ctx, sent, userId);
  },
});

type SendPlaceArgs = {
  p_sealed_spot?: string; p_latitude?: number; p_longitude?: number; p_place_name?: string | null;
  p_place_city?: string | null; p_place_country_code?: string | null; p_taken_on?: string | null; p_client_operation_id: string;
};

/** The round fields a send stores and the request it fingerprints. An encrypted account sends only the sealed spot. */
async function sendPlace(ctx: ReaderCtx, args: SendPlaceArgs, scope: { userId: string; coupleId: string; roundId: string }) {
  const plain = [args.p_latitude, args.p_longitude, args.p_place_name, args.p_place_city, args.p_place_country_code, args.p_taken_on]
    .some((value) => value !== undefined && value !== null);
  if (args.p_sealed_spot !== undefined || (await encryptionRequired(ctx, scope.userId))) {
    if (plain || args.p_sealed_spot === undefined) return refuseEncryption();
    const operationId = uuidArg(args.p_client_operation_id);
    // Authenticated before deduplication, so a replay from a revoked device is refused too.
    await requireSealedSpot(ctx, args.p_sealed_spot, { ...scope, operationId });
    return { fields: { sealed_spot: args.p_sealed_spot, spot_revision: operationId }, request: [args.p_sealed_spot] };
  }
  if (args.p_latitude === undefined || args.p_longitude === undefined) return fail("23514", "latitude and longitude are required");
  const spot = requireCoordinate(args.p_latitude, args.p_longitude);
  const placeName = placeNameArg(args.p_place_name);
  if (placeName === "invalid") fail("23514", "place name must be 1 to 120 plain characters");
  const placeCity = placeNameArg(args.p_place_city, PLACE_CITY_MAX);
  if (placeCity === "invalid") fail("23514", "place city must be 1 to 80 plain characters");
  const placeCountry = countryCodeArg(args.p_place_country_code);
  if (placeCountry === "invalid") fail("23514", "place country must be a two letter code");
  const takenOn = args.p_taken_on ?? undefined;
  if (takenOn !== undefined && !isTakenOn(takenOn, Date.now())) fail("23514", "taken on must be a date no later than tomorrow");
  return {
    fields: {
      spot_latitude: spot.latitude,
      spot_longitude: spot.longitude,
      ...(placeName !== undefined ? { place_name: placeName } : {}),
      ...(placeCity !== undefined ? { place_city: placeCity } : {}),
      ...(placeCountry !== undefined ? { place_country_code: placeCountry } : {}),
      ...(takenOn !== undefined ? { taken_on: takenOn } : {}),
    },
    request: [spot.latitude, spot.longitude, placeName ?? "", placeCity ?? "", placeCountry ?? "", takenOn ?? ""],
  };
}

/**
 * The caller's guess for a round that waits for it. Scores it by distance, adds the points to the
 * shared total and to the caller's own total, and starts the caller's turn to send. Queues the result push a minute ahead, so a
 * send in that time sends one push for both.
 *
 * Result: the guessed round with the real spot.
 */
export const submit_guess_my_spot_guess = readerMutation("guessMySpot:submit_guess_my_spot_guess", {
  args: {
    p_round_id: v.string(),
    /** An encrypted guess replaces the two coordinates. */
    p_sealed_guess: v.optional(v.string()),
    p_latitude: v.optional(v.number()),
    p_longitude: v.optional(v.number()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    // Before the replay check too, so a replay never hands the spot to someone who lost access.
    const { round, game } = await requireRound(ctx, userId, roundId);
    const sealed = args.p_sealed_guess !== undefined || round.sealed_spot !== undefined || (await encryptionRequired(ctx, userId));
    let guess: Coordinate | undefined;
    const operationId = uuidArg(args.p_client_operation_id);
    if (sealed) {
      if (args.p_latitude !== undefined || args.p_longitude !== undefined || args.p_sealed_guess === undefined) return refuseEncryption();
      // Authenticated before deduplication, so a replay from a revoked device is refused too.
      await requireSealedGuess(ctx, args.p_sealed_guess, { userId, coupleId: round.couple_id, roundId, operationId });
    } else {
      if (args.p_latitude === undefined || args.p_longitude === undefined) return fail("23514", "latitude and longitude are required");
      guess = requireCoordinate(args.p_latitude, args.p_longitude);
    }
    let updatedRound = round;

    // The round view holds the spot, and a stored response outlives the round for 30 days.
    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "submit_guess_my_spot_guess",
        scope: "games",
        request: ["submit_guess_my_spot_guess", roundId, ...(guess ? [guess.latitude, guess.longitude] : [args.p_sealed_guess])],
      }),
      async () => {
        if (round.guesser_user_id !== userId) fail("42501", "only the guesser can guess this round");
        if (isGuessed(round)) fail("23514", "this round already has a guess");

        const now = nowIso();
        // An encrypted guess is scored once a phone has opened the spot (`score_guess_my_spot_round`).
        const scored = guess && round.spot_latitude !== undefined && round.spot_longitude !== undefined
          ? haversineMeters(guess, { latitude: round.spot_latitude, longitude: round.spot_longitude })
          : undefined;
        if (guess && scored === undefined) return refuseEncryption();
        const points = scored === undefined ? undefined : pointsFor(scored);
        const patch = guess
          ? { guess_latitude: guess.latitude, guess_longitude: guess.longitude, distance_m: scored, points, guessed_at: now }
          : { sealed_guess: args.p_sealed_guess, guess_revision: operationId, guessed_at: now };
        const touched = withUpdatedAt(patch);
        await ctx.db.patch(round._id, touched);
        updatedRound = { ...round, ...touched };
        await patchGame(ctx, game, {
          ...(points !== undefined ? {
            shared_points: game.shared_points + points,
            points_by_user: { ...game.points_by_user, [userId]: (game.points_by_user[userId] ?? 0) + points },
          } : {}),
          turn_started_at: now,
          turn_reminder_sent_at: undefined,
        });
        await enqueueGamePush(ctx, {
          kind: "game_result",
          game_kind: "guess_my_spot",
          couple_id: round.couple_id,
          game_id: game.id,
          round_id: round.id,
          actor_user_id: userId,
          recipient_user_id: round.sender_user_id,
          dedupe_key: `game_result:${round.id}`,
          skipIfPresent: true,
          delay_ms: RESULT_PUSH_DELAY_MS,
        });
        return null;
      },
    );
    const current = await getByUuid(ctx, "guess_my_spot_rounds", roundId);
    return roundJson(ctx, current ?? updatedRound, userId);
  },
});

/**
 * Scores an encrypted round from the distance a partner's phone measured after opening the spot
 * and the guess. Either partner may send it. The first distance stands, so a repeat is harmless.
 *
 * Result: the round as `get_guess_my_spot` shows it to the caller.
 */
export const score_guess_my_spot_round = readerMutation("guessMySpot:score_guess_my_spot_round", {
  args: { p_round_id: v.string(), p_distance_m: v.number() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const distance = distanceArg(args.p_distance_m);
    const { round, game } = await requireRound(ctx, userId, uuidArg(args.p_round_id));
    if (round.sealed_guess === undefined || !(await encryptionRequired(ctx, userId))) return refuseEncryption();
    if (round.distance_m === undefined) {
      const points = pointsFor(distance);
      const touched = withUpdatedAt({ distance_m: distance, points });
      await ctx.db.patch(round._id, touched);
      const guesser = round.guesser_user_id;
      await patchGame(ctx, game, {
        shared_points: game.shared_points + points,
        points_by_user: { ...game.points_by_user, [guesser]: (game.points_by_user[guesser] ?? 0) + points },
      });
    }
    const current = await getByUuid(ctx, "guess_my_spot_rounds", round.id);
    return roundJson(ctx, current!, userId);
  },
});

/** Keeps the first time the caller saw a guessed round's reveal. Safe to repeat. Result: `{ round_id, reveal_seen_at }`. */
export const mark_guess_my_spot_reveal_seen = readerMutation("guessMySpot:mark_guess_my_spot_reveal_seen", {
  args: { p_round_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const { round, game } = await requireRound(ctx, userId, uuidArg(args.p_round_id));
    if (!isGuessed(round)) fail("23514", "the round has no guess yet");
    const field = round.sender_user_id === userId ? "sender_reveal_seen_at" : "guesser_reveal_seen_at";
    const seen = round[field];
    if (seen !== undefined) return { round_id: round.id, reveal_seen_at: seen };

    const now = nowIso();
    await ctx.db.patch(round._id, withUpdatedAt({ [field]: now }));
    await patchGame(ctx, game);
    return { round_id: round.id, reveal_seen_at: now };
  },
});

/**
 * The sender deletes a round from "Our places", for both partners. Only once both have seen its
 * reveal, so no turn or reveal still needs it. The photo is deleted, and the points stay. A repeat
 * returns the same answer.
 *
 * Result: `{ round_id, deleted_at }`.
 */
export const delete_guess_my_spot_round = mutation({
  args: { p_round_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const roundId = uuidArg(args.p_round_id);
    // Before the replay check too, so a replay never answers someone who lost access.
    await requireRound(ctx, userId, roundId);

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "delete_guess_my_spot_round",
        scope: "games",
        request: ["delete_guess_my_spot_round", roundId],
      }),
      async () => {
        await assertNoPendingAccountDeletion(ctx, userId);
        const { round, game } = await requireRound(ctx, userId, roundId);
        if (round.sender_user_id !== userId) fail("42501", "only the sender can delete this round");
        if (round.deleted_at !== undefined) return { round_id: round.id, deleted_at: round.deleted_at };
        if (round.sender_reveal_seen_at === undefined || round.guesser_reveal_seen_at === undefined) {
          fail("23514", "this round can't be deleted yet");
        }
        const now = nowIso();
        // The points stay. An encrypted round's place and guess go with its photo.
        await ctx.db.patch(round._id, withUpdatedAt({ deleted_at: now,
          ...(round.sealed_spot !== undefined ? { sealed_spot: undefined, spot_revision: undefined } : {}),
          ...(round.sealed_guess !== undefined ? { sealed_guess: undefined, guess_revision: undefined } : {}) }));
        await patchGame(ctx, game);
        // After the round's last write, so the sweep sees it deleted.
        await queueOrphanedMediaAssetForDelete(ctx, round.photo_media_asset_id);
        return { round_id: round.id, deleted_at: now };
      },
    );
  },
});
