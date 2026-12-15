// The content of an App Review demo couple. `redeemReviewAccess` (lib/reviewAccess.ts) runs
// `seed_review_demo_couple` once the couple and its members exist. Everything here is the demo
// partner's, so the reviewer finds a drawing on their widget, an answer waiting for theirs, memories,
// countdowns, a letter, a chat and games where it is their turn. Nothing here pushes to the reviewer.
//
// It is its own module, reached with `ctx.runMutation`, because it loads every game's rules and
// `pairing.ts`, whose functions run on every invite, must not.
import { v, type Infer } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internalMutation } from "./_generated/server";
import { replay, type BoardRules } from "./lib/boardGames";
import { BOARD_RULES } from "./lib/boardGameRules";
import { catalogTopic, drawTopicChoices, markTopicUsed } from "./lib/consensio";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { insertDailyAnswer } from "./lib/dailyAnswers";
import { insertDailyQuestionInstance, QuestionContentReader } from "./lib/dailyQuestions";
import { getByUuid, type WriterCtx } from "./lib/db";
import { fail } from "./lib/errors";
import { DIFFICULTY_POINTS, normalizeCustomWord } from "./lib/gameWords";
import { newUuid } from "./lib/ids";
import { parseLetterBody } from "./lib/letters";
import { ludoMove } from "./lib/ludo";
import { addStoredMediaBytes } from "./lib/mediaStorage";
import { encryptionRequired, refuseEncryption } from "./lib/encryption";
import { matchKey, normalizeWord, patchGame as patchMindMeldGame, validateWord } from "./lib/mindMeld";
import { applyPiccanteAction, newPiccanteState, type PiccanteAction } from "./lib/piccante";
import { REVIEW_DEMO_MEDIA, type ReviewDemoMediaKey, type ReviewDemoPhotoKey } from "./lib/reviewDemoMedia";
import { normalizeDareWord, requireStoryLine } from "./lib/storyChain";
import { refreshThreadSummary } from "./lib/threadSummary";
import { addDaysToDate, addMs, nowIso } from "./lib/time";
import { reviewDemoStagedMedia } from "./lib/validators";
import {
  getOrCreateWidgetCanvas,
  insertWidgetDrawingRevision,
  isUsableWidgetPayloadAsset,
  parseWidgetDrawingPayload,
} from "./lib/widgetDrawings";
import { insertMemory, insertMemoryMedia, insertMemoryNote } from "./memories";
import { insertGame as insertMindMeldGame } from "./mindMeld";
import { insertConversationThread } from "./threads";

const MINUTE_MS = 60_000;

/** Everything the demo partner wrote. The 12 days ties the widget drawing, the countdown and the chat together. */
const DEMO_COPY = {
  widgetDrawing: { minutesAgo: 180 },
  countdowns: [
    { title: "Next visit", inDays: 12 },
    { title: "Trip to Lisbon", inDays: 49 },
  ],
  dailyAnswer: {
    questionKey: "future_first_meal_together",
    text: "Pancakes at the little café by the station. You get the blueberry ones and I steal half.",
    minutesAgo: 60,
  },
  memories: [
    {
      title: "Beach day",
      note: "Windy, sandy and perfect. The ice cream melted faster than we could eat it.",
      daysAgo: 103,
      place: { name: "Søndervig Strand", latitude: 56.1189, longitude: 8.1129, city: "Ringkøbing", country_code: "DK" },
      photos: ["beach_dunes", "beach_ice_cream"],
    },
    {
      title: "A day in Copenhagen",
      note: "You showed me your favorite bakery, and now I get why you go every Sunday.",
      daysAgo: 58,
      place: { name: "Nyhavn", latitude: 55.6798, longitude: 12.5907, city: "København", country_code: "DK" },
      photos: ["copenhagen_nyhavn", "copenhagen_cafe"],
    },
    {
      title: "Cabin weekend",
      note: "You beat me at cards every single night. I want a rematch at Christmas.",
      daysAgo: 19,
      place: { name: "Norefjell", latitude: 60.2106, longitude: 9.5562, city: "Krødsherad", country_code: "NO" },
      photos: ["cabin_lake", "cabin_living_room", "cabin_cocoa"],
    },
  ],
  chat: [
    { minutesAgo: 55, body: "Pancakes for breakfast, pizza for dinner. Deal?" },
    { minutesAgo: 54, body: "12 days. I'm counting." },
    { minutesAgo: 12, body: "Also, it's your turn in about five games 😄" },
  ],
  letter: {
    template: "miss_you",
    body: "I miss the small things most. Your coffee next to mine in the morning, and you humming while you cook. 12 more days, and then I'm stealing half your pancakes again.",
    minutesAgo: 120,
  },
  homeNote: { text: "Miss you 🫶", minutesAgo: 30 },
  piccante: { size: 4, tile: 6, note: "Loser makes breakfast", minutesAgo: 40 },
  // A 6 brings a pawn out and gives another roll, so the partner moves three times and passes the turn.
  ludoMoves: [ludoMove(6, 0), ludoMove(6, 1), ludoMove(5, 0)],
  connectFourMoves: [3],
  boardMinutesAgo: 35,
  mindMeld: { word: "breakfast", minutesAgo: 33 },
  storyChain: {
    line: "On the night train to Oslo, the only other passenger was a cat with a tiny suitcase.",
    dareWord: "umbrella",
    minutesAgo: 25,
  },
  consensio: { topicId: "big_breakfast", spot: 90, minutesAgo: 20 },
  drawAndGuess: { word: "snail", minutesAgo: 15 },
} as const satisfies {
  memories: readonly { photos: readonly ReviewDemoPhotoKey[]; [key: string]: unknown }[];
  letter: { template: Doc<"letters">["template_key"]; [key: string]: unknown };
  [key: string]: unknown;
};

type Demo = {
  ctx: WriterCtx;
  coupleId: string;
  partnerId: string;
  reviewerId: string;
  media: Infer<typeof reviewDemoStagedMedia>;
  now: string;
  day: Doc<"couple_days">;
};

function minutesAgo(demo: Demo, minutes: number): string {
  return addMs(demo.now, -minutes * MINUTE_MS);
}

export const seed_review_demo_couple = internalMutation({
  args: {
    couple_id: v.string(),
    partner_user_id: v.string(),
    reviewer_user_id: v.string(),
    media: reviewDemoStagedMedia,
  },
  handler: async (ctx, args): Promise<null> => {
    if (await encryptionRequired(ctx, args.reviewer_user_id) || await encryptionRequired(ctx, args.partner_user_id)) {
      return refuseEncryption();
    }
    const now = nowIso();
    const day = (await getByUuid(ctx, "couple_days", await getOrCreateCoupleDayAt(ctx, args.couple_id, now)))!;
    const demo: Demo = {
      ctx,
      coupleId: args.couple_id,
      partnerId: args.partner_user_id,
      reviewerId: args.reviewer_user_id,
      media: args.media,
      now,
      day,
    };
    await seedWidgetDrawing(demo);
    await seedCountdowns(demo);
    await seedDailyAnswer(demo);
    await seedMemories(demo);
    await seedChat(demo);
    await seedLetter(demo);
    await seedHomeNote(demo);
    await seedGames(demo);
    return null;
  },
});

// --- Media --------------------------------------------------------------------

type AssetPlace = {
  bucket: Doc<"media_assets">["bucket"];
  storagePath: (assetId: string) => string;
  parentKind: Doc<"media_assets">["reserved_parent_kind"];
  parentId: string;
  purpose: Doc<"media_assets">["upload_purpose"];
  mediaType: Doc<"media_assets">["media_type"];
};

/** The partner's finalized asset for a staged file, as `finalize_media_upload` would have left it. */
async function insertDemoAsset(demo: Demo, key: ReviewDemoMediaKey, place: AssetPlace): Promise<Doc<"media_assets">> {
  const { ctx } = demo;
  const file = REVIEW_DEMO_MEDIA[key];
  const storageId = demo.media[key];
  const blob = await ctx.db.system.get(storageId);
  if (!blob || blob.size !== file.bytes) {
    return fail("55000", `staged review demo file ${key} is missing; run ios/Scripts/mint-review-codes.mjs`);
  }
  await addStoredMediaBytes(ctx, demo.partnerId, file.bytes);
  const id = newUuid();
  const docId = await ctx.db.insert("media_assets", {
    id,
    owner_user_id: demo.partnerId,
    couple_id: demo.coupleId,
    reserved_parent_kind: place.parentKind,
    reserved_parent_id: place.parentId,
    reserved_by_client_operation_id: newUuid(),
    bucket: place.bucket,
    storage_path: place.storagePath(id),
    media_type: place.mediaType,
    upload_purpose: place.purpose,
    expected_media_type: place.mediaType,
    expected_bucket: place.bucket,
    mime_type: file.contentType,
    byte_size: file.bytes,
    sha256: file.sha256,
    ...("width" in file ? { width: file.width, height: file.height } : {}),
    upload_status: "finalized",
    upload_expires_at: demo.now,
    upload_finalized_at: demo.now,
    moderation_status: "visible",
    storage_delete_status: "none",
    storage_delete_attempts: 0,
    storage_id: storageId,
    created_at: demo.now,
    updated_at: demo.now,
  });
  return (await ctx.db.get(docId))!;
}

// --- Home -----------------------------------------------------------------------

/** The partner's plane as the widget's drawing. It is what the reviewer unwraps after joining. */
async function seedWidgetDrawing(demo: Demo): Promise<void> {
  const { ctx, coupleId, partnerId } = demo;
  const file = REVIEW_DEMO_MEDIA.widget_drawing;
  const canvas = await getOrCreateWidgetCanvas(ctx, coupleId);
  const revisionId = newUuid();
  const storagePath = `${coupleId}/${canvas.id}/revisions/${revisionId}/drawing.pkdrawing`;
  const asset = await insertDemoAsset(demo, "widget_drawing", {
    bucket: "widget-drawings",
    storagePath: () => storagePath,
    parentKind: "widget_drawing_revision",
    parentId: revisionId,
    purpose: "widget_drawing_payload",
    mediaType: "drawing_payload",
  });
  const payload = parseWidgetDrawingPayload({
    p_payload_bytes: file.bytes,
    p_uncompressed_bytes: file.bytes,
    p_compression: "none",
    p_stroke_count: file.strokes,
    p_point_count: file.points,
    p_bounds: { ...file.bounds },
    p_sha256_hex: file.sha256,
    p_client_decode_validated_at: demo.now,
    p_client_renderer_version: "1",
    p_client_validation_version: "1",
  });
  if (!isUsableWidgetPayloadAsset(asset, { ownerUserId: partnerId, coupleId, storagePath, payload })) {
    fail("23514", "review demo widget drawing is not usable");
  }
  const { revision } = await insertWidgetDrawingRevision(ctx, canvas, {
    id: revisionId,
    authorUserId: partnerId,
    parentRevisionId: undefined,
    payloadMediaAssetId: asset.id,
    payload,
    alert: false,
  });
  const drawnAt = minutesAgo(demo, DEMO_COPY.widgetDrawing.minutesAgo);
  await ctx.db.patch(revision._id, { created_at: drawnAt, updated_at: drawnAt });
}

async function seedCountdowns(demo: Demo): Promise<void> {
  for (const countdown of DEMO_COPY.countdowns) {
    await demo.ctx.db.insert("countdowns", {
      id: newUuid(),
      couple_id: demo.coupleId,
      title: countdown.title,
      target_date: addDaysToDate(demo.day.local_date, countdown.inDays),
      created_by_user_id: demo.partnerId,
      last_edited_by_user_id: demo.partnerId,
      created_at: demo.now,
      updated_at: demo.now,
    });
  }
}

async function seedHomeNote(demo: Demo): Promise<void> {
  await demo.ctx.db.insert("couple_notes", {
    couple_id: demo.coupleId,
    user_id: demo.partnerId,
    text: DEMO_COPY.homeNote.text,
    created_at: minutesAgo(demo, DEMO_COPY.homeNote.minutesAgo),
  });
}

// --- Today's question -------------------------------------------------------------

/** The active version of a system question, or a failure: the demo depends on this exact question. */
async function systemQuestionVersionId(ctx: WriterCtx, key: string): Promise<string> {
  const collection = await ctx.db
    .query("question_collections")
    .withIndex("by_kind_status", (q) => q.eq("kind", "system").eq("status", "active"))
    .first();
  const question = collection
    ? await ctx.db
        .query("questions")
        .withIndex("by_collection_id_key", (q) => q.eq("collection_id", collection.id).eq("key", key))
        .unique()
    : null;
  const version = question
    ? await ctx.db
        .query("question_versions")
        .withIndex("by_question_id_status", (q) => q.eq("question_id", question.id).eq("status", "active"))
        .first()
    : null;
  const content = version ? await new QuestionContentReader(ctx).get(version.id) : null;
  if (!content || !content.answer_kinds.includes("text")) {
    return fail("55000", `review demo question ${key} is not in the catalog with a written answer; sync the catalog`);
  }
  return content.version.id;
}

/** Today's question with only the partner's answer, which the reviewer sees once they answer. */
async function seedDailyAnswer(demo: Demo): Promise<void> {
  const { ctx } = demo;
  const copy = DEMO_COPY.dailyAnswer;
  const versionId = await systemQuestionVersionId(ctx, copy.questionKey);
  const instanceId = await insertDailyQuestionInstance(ctx, { couple_day_id: demo.day.id, question_version_id: versionId });
  const instance = (await getByUuid(ctx, "daily_question_instances", instanceId))!;
  // Within today, so the answer counts for the day it belongs to.
  const hourAgo = minutesAgo(demo, copy.minutesAgo);
  const answeredAt = hourAgo > demo.day.starts_at ? hourAgo : demo.day.starts_at;
  const answerId = newUuid();
  await insertDailyAnswer(ctx, {
    userId: demo.partnerId,
    instance,
    answerId,
    textBody: copy.text,
    selectedPartnerUserId: null,
    selectedOption: null,
    mediaAssetIds: [],
    notifyPartner: false,
    answeredAt,
  });
  const answer = (await getByUuid(ctx, "daily_question_answers", answerId))!;
  await ctx.db.patch(answer._id, { created_at: answeredAt, updated_at: answeredAt });
}

// --- Memories, chat and letter -----------------------------------------------------

async function seedMemories(demo: Demo): Promise<void> {
  const { ctx, coupleId, partnerId } = demo;
  // Oldest first, so the newest memory is the last one made.
  for (const copy of DEMO_COPY.memories) {
    const memory = await insertMemory(
      ctx,
      {
        id: newUuid(),
        couple_id: coupleId,
        title: copy.title,
        memory_date: addDaysToDate(demo.day.local_date, -copy.daysAgo),
        place: { ...copy.place },
        created_by_user_id: partnerId,
        last_edited_by_user_id: partnerId,
      },
      false,
    );
    await insertMemoryNote(ctx, { memory_id: memory.id, user_id: partnerId, body: copy.note });
    for (const [index, key] of copy.photos.entries()) {
      const linkId = newUuid();
      const asset = await insertDemoAsset(demo, key, {
        bucket: "couple-media",
        storagePath: (assetId) => `${coupleId}/image/${assetId}.jpg`,
        parentKind: "memory_media",
        parentId: linkId,
        purpose: "memory_photo",
        mediaType: "image",
      });
      await insertMemoryMedia(ctx, {
        id: linkId,
        memory_id: memory.id,
        media_asset_id: asset.id,
        owner_user_id: partnerId,
        sort_order: index + 1,
      });
    }
  }
}

/** The couple chat with the partner's newest messages unread. */
async function seedChat(demo: Demo): Promise<void> {
  const { ctx, coupleId, partnerId } = demo;
  const threadId = await insertConversationThread(ctx, { couple_id: coupleId, kind: "couple", created_by_user_id: partnerId });
  for (const message of DEMO_COPY.chat) {
    const sentAt = minutesAgo(demo, message.minutesAgo);
    await ctx.db.insert("thread_messages", {
      id: newUuid(),
      thread_id: threadId,
      couple_id: coupleId,
      sender_user_id: partnerId,
      body: message.body,
      moderation_status: "visible",
      created_at: sentAt,
      updated_at: sentAt,
    });
  }
  await refreshThreadSummary(ctx, threadId);
}

/** A letter that arrived and waits for the reviewer to open it. */
async function seedLetter(demo: Demo): Promise<void> {
  const copy = DEMO_COPY.letter;
  const sentAt = minutesAgo(demo, copy.minutesAgo);
  await demo.ctx.db.insert("letters", {
    id: newUuid(),
    couple_id: demo.coupleId,
    author_user_id: demo.partnerId,
    recipient_user_id: demo.reviewerId,
    template_key: copy.template,
    body: parseLetterBody(copy.body),
    delivery_kind: "now",
    deliver_at: sentAt,
    waits_since: sentAt,
    state: "delivered",
    delivered_at: sentAt,
    moderation_status: "visible",
    created_at: sentAt,
  });
}

// --- Games ---------------------------------------------------------------------

/** The partner picked the settings and made the first move of each game, so every game waits for the reviewer. */
async function seedGames(demo: Demo): Promise<void> {
  await demo.ctx.db.insert("game_settings", {
    couple_id: demo.coupleId,
    // What the app suggests first.
    play_style: "against",
    language: "en",
    updated_by_user_id: demo.partnerId,
    // Without the reviewer, so the app shows them what the partner picked.
    seen_by_user_ids: [demo.partnerId],
    created_at: demo.now,
    updated_at: demo.now,
  });
  await seedPiccante(demo);
  await seedBoardGame(demo, "ludo", DEMO_COPY.ludoMoves);
  await seedBoardGame(demo, "connect_four", DEMO_COPY.connectFourMoves);
  await seedMindMeld(demo);
  await seedStoryChain(demo);
  await seedConsensio(demo);
  await seedDrawAndGuess(demo);
}

async function seedPiccante(demo: Demo): Promise<void> {
  const copy = DEMO_COPY.piccante;
  const at = minutesAgo(demo, copy.minutesAgo);
  const actions: PiccanteAction[] = [
    { kind: "size", size: copy.size },
    { kind: "hide", tile: copy.tile, note: copy.note },
  ];
  const state = actions.reduce(
    (current, action) => applyPiccanteAction(current, demo.partnerId, action, at),
    newPiccanteState(demo.partnerId, demo.reviewerId, 1, at),
  );
  if (state.turn_user_id !== demo.reviewerId) fail("XX000", "review demo Piccante does not wait for the reviewer");
  await demo.ctx.db.insert("piccante_games", {
    id: newUuid(),
    couple_id: demo.coupleId,
    version: 1 + actions.length,
    state,
    wins_by_user: {},
    games_finished: 0,
    turn_started_at: at,
    created_at: at,
    updated_at: at,
  });
}

/** A board game the partner started and moved in until the turn passed to the reviewer. */
async function seedBoardGame(demo: Demo, kind: "ludo" | "connect_four", moves: readonly number[]): Promise<void> {
  const rules: BoardRules<any> = BOARD_RULES[kind];
  const state = replay(rules, moves);
  // The partner is player one.
  if (state === null || rules.outcome(state) !== null || rules.next(state) !== 2) {
    fail("XX000", `review demo ${kind} does not wait for the reviewer`);
  }
  const at = minutesAgo(demo, DEMO_COPY.boardMinutesAgo);
  await demo.ctx.db.insert("board_games", {
    id: newUuid(),
    couple_id: demo.coupleId,
    kind,
    game_number: 1,
    status: "playing",
    first_user_id: demo.partnerId,
    moves: [...moves],
    turn_user_id: demo.reviewerId,
    win_line: [],
    colors_by_user: kind === "ludo" ? { [demo.partnerId]: "pink", [demo.reviewerId]: "lavender" } : undefined,
    wins_by_user: {},
    draws: 0,
    games_finished: 0,
    started_at: at,
    turn_started_at: at,
    version: 1 + moves.length,
    created_by_user_id: demo.partnerId,
    created_at: at,
    updated_at: at,
  });
}

/** Round 1 with the partner's word locked in. */
async function seedMindMeld(demo: Demo): Promise<void> {
  const { ctx, coupleId } = demo;
  const word = normalizeWord(DEMO_COPY.mindMeld.word);
  if (validateWord(word) !== null) fail("23514", "review demo Mind Meld word is not allowed");
  const game = (await getByUuid(ctx, "mind_meld_games", await insertMindMeldGame(ctx, coupleId, demo.partnerId, null)))!;
  const round = (await ctx.db
    .query("mind_meld_rounds")
    .withIndex("by_game_id_round_number", (q) => q.eq("game_id", game.id).eq("round_number", 1))
    .unique())!;
  const lockedAt = minutesAgo(demo, DEMO_COPY.mindMeld.minutesAgo);
  await ctx.db.insert("mind_meld_words", {
    round_id: round.id,
    game_id: game.id,
    couple_id: coupleId,
    user_id: demo.partnerId,
    word,
    match_key: matchKey(word),
    locked_at: lockedAt,
  });
  await ctx.db.patch(round._id, { waiting_since: lockedAt, updated_at: lockedAt });
  await patchMindMeldGame(ctx, game);
}

/** A story the partner opened with their own first line and a word for the reviewer's line. */
async function seedStoryChain(demo: Demo): Promise<void> {
  const copy = DEMO_COPY.storyChain;
  const at = minutesAgo(demo, copy.minutesAgo);
  const gameId = newUuid();
  const storyId = newUuid();
  await demo.ctx.db.insert("story_chain_stories", {
    id: storyId,
    game_id: gameId,
    couple_id: demo.coupleId,
    story_number: 1,
    starter_user_id: demo.partnerId,
    state: "writing",
    lines: [
      {
        id: newUuid(),
        number: 1,
        author_user_id: demo.partnerId,
        text: requireStoryLine(copy.line),
        dare_word: normalizeDareWord(copy.dareWord),
        created_at: at,
      },
    ],
    seen_by: [],
    created_at: at,
    updated_at: at,
  });
  await demo.ctx.db.insert("story_chain_games", {
    id: gameId,
    couple_id: demo.coupleId,
    state: "writing",
    turn_user_id: demo.reviewerId,
    turn_number: 2,
    current_story_id: storyId,
    story_count: 1,
    finished_count: 0,
    turn_started_at: at,
    // Made, started and written in: three changes.
    version: 3,
    created_by_user_id: demo.partnerId,
    created_at: at,
    updated_at: at,
  });
}

/** The partner's spot on a catalog topic, for the reviewer to guess. */
async function seedConsensio(demo: Demo): Promise<void> {
  const { ctx, coupleId } = demo;
  const copy = DEMO_COPY.consensio;
  const topic = catalogTopic("en", copy.topicId) ?? fail("55000", `review demo Consensio topic ${copy.topicId} is gone`);
  const at = minutesAgo(demo, copy.minutesAgo);
  const gameId = newUuid();
  await markTopicUsed(ctx, coupleId, topic.language, topic.topic_id);
  await ctx.db.insert("consensio_games", {
    id: gameId,
    couple_id: coupleId,
    turn_user_id: demo.reviewerId,
    turn_started_at: at,
    // The reviewer's topics for when they place after guessing.
    choices: await drawTopicChoices(ctx, coupleId, "en"),
    shared_points: 0,
    round_count: 1,
    version: 2,
    created_by_user_id: demo.partnerId,
    created_at: at,
    updated_at: at,
  });
  await ctx.db.insert("consensio_rounds", {
    id: newUuid(),
    game_id: gameId,
    couple_id: coupleId,
    round_number: 1,
    placer_user_id: demo.partnerId,
    guesser_user_id: demo.reviewerId,
    topic_id: topic.topic_id,
    language: topic.language,
    subject: topic.subject,
    left_end: topic.left_end,
    right_end: topic.right_end,
    spot: copy.spot,
    placed_at: at,
    created_at: at,
    updated_at: at,
  });
}

/** The partner's drawing of their own word, for the reviewer to guess. */
async function seedDrawAndGuess(demo: Demo): Promise<void> {
  const { ctx, coupleId } = demo;
  const copy = DEMO_COPY.drawAndGuess;
  const at = minutesAgo(demo, copy.minutesAgo);
  const gameId = newUuid();
  const roundId = newUuid();
  const asset = await insertDemoAsset(demo, "guess_drawing", {
    bucket: "game-drawings",
    storagePath: (assetId) => `${coupleId}/${gameId}/rounds/${roundId}/${assetId}.pkdrawing`,
    parentKind: "game_move",
    parentId: roundId,
    purpose: "game_drawing_payload",
    mediaType: "drawing_payload",
  });
  await ctx.db.insert("games", {
    id: gameId,
    couple_id: coupleId,
    kind: "draw_and_guess",
    state: "guessing",
    turn_user_id: demo.reviewerId,
    turn_number: 1,
    current_round_id: roundId,
    shared_points: 0,
    points_by_user: {},
    turn_started_at: at,
    // Made, a word picked and the drawing sent: three changes.
    version: 3,
    created_by_user_id: demo.partnerId,
    created_at: at,
    updated_at: at,
  });
  await ctx.db.insert("game_moves", {
    id: roundId,
    game_id: gameId,
    couple_id: coupleId,
    round_number: 1,
    drawer_user_id: demo.partnerId,
    guesser_user_id: demo.reviewerId,
    state: "guessing",
    chat_result_available: false,
    difficulty: "custom",
    word: normalizeCustomWord(copy.word),
    points: DIFFICULTY_POINTS.custom,
    drawing_media_asset_id: asset.id,
    drawing_submitted_at: at,
    started_at: at,
    speed_bonus: 0,
    attempt_count: 0,
    created_at: at,
    updated_at: at,
  });
}
