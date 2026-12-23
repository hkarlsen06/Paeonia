import type { Doc } from "../_generated/dataModel";
import { hasRelationshipBlock, listActiveMembers } from "./access";
import { isVisibleAnswer, visibleAnswersOf } from "./dailyQuestions";
import { requireOwnerDescriptor } from "./dataExportProtection";
import { getByUuid, type ReaderCtx } from "./db";
import { refuseEncryption, sealedHeader } from "./encryption";
import { hasStrip, isPartIndex } from "./exquisiteCorpse";
import { canReadMediaAsset } from "./mediaAssets";
import { isUsableMediaAsset } from "./mediaAssetState";
import { piccanteObject } from "./piccanteProtection";

/**
 * Gated envelopes the approving phone may hand over keys for. The page goes to the approver's phone,
 * which passes on only their wrapping keys. The page holds what both current partners can already read
 * in their ordinary projections, plus the unopened letters the approver wrote. It holds nothing
 * personal, support-related or otherwise unreleased. A letter's key opens nothing until the server
 * has delivered the letter and its recipient opens it (`letters.ts`).
 * Each page reads one source through a couple-first index. The cursor only selects a position:
 * every row and envelope is authorized again, so a forged cursor can only skip or repeat rows.
 */

const PAGE = 32;

type Pair = {
  coupleId: string;
  approverId: string;
  requesterId: string;
  users: ReadonlySet<string>;
  /** Epoch id to the archive each member signed with in it. */
  archives: ReadonlyMap<string, ReadonlyMap<string, string>>;
};

type Expected = { author: string; kind: string; objects: readonly string[]; revision?: string };

/** The envelope if it is a released gated item bound to this row, otherwise null. Never throws. */
function released(pair: Pair, value: unknown, expected: Expected): string | null {
  if (typeof value !== "string" || !value.startsWith("p1.")) return null;
  let header: ReturnType<typeof sealedHeader>;
  try {
    header = sealedHeader(value);
  } catch {
    return null;
  }
  const signer = header.epoch ? pair.archives.get(header.epoch)?.get(header.author) : undefined;
  if (header.audience !== "g" || header.couple !== pair.coupleId || header.author !== expected.author ||
      !pair.users.has(header.author) || signer !== header.archive || header.kind !== expected.kind ||
      !expected.objects.some((object) => object.toLowerCase() === header.object) ||
      (expected.revision !== undefined && expected.revision.toLowerCase() !== header.revision)) return null;
  return value;
}

type Page = { envelopes: string[]; isDone: boolean; continueCursor: string };
type Source = (ctx: ReaderCtx, pair: Pair, cursor: string | null) => Promise<Page>;

const paged = { numItems: PAGE };

/** Both answers on an active instance reveal both. Only the pair's own answers count. */
const dailyAnswers: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("daily_question_instances")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", pair.coupleId).eq("status", "active"))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const instance of page.page) {
    const answers = (await visibleAnswersOf(ctx, instance.id)).filter((answer) => pair.users.has(answer.user_id));
    if (new Set(answers.map((answer) => answer.user_id)).size !== 2 || answers.length !== 2) continue;
    for (const answer of answers) {
      if (!answer.answer_revision || (answer.answer_topic_id && answer.answer_topic_id !== instance.question_id)) continue;
      const content = { author: answer.user_id, revision: answer.answer_revision,
        objects: [`${answer.id}:${answer.answer_topic_id ?? instance.id}`] };
      for (const [kind, value] of [
        ["daily_text", answer.sealed_text], ["daily_option", answer.sealed_option_choice],
        ["daily_partner", answer.sealed_partner_choice],
      ] as const) {
        const envelope = released(pair, value, { ...content, kind });
        if (envelope) envelopes.push(envelope);
      }
      if (await hasUsableMedia(ctx, answer)) {
        const description = released(pair, answer.media_accessibility_text, {
          author: answer.user_id, kind: "media_description", objects: [answer.id],
        });
        if (description) envelopes.push(description);
      }
    }
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

async function hasUsableMedia(ctx: ReaderCtx, answer: Doc<"daily_question_answers">) {
  const links = await ctx.db.query("daily_answer_media")
    .withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", answer.id)).take(10);
  for (const link of links) {
    const asset = await getByUuid(ctx, "media_assets", link.media_asset_id);
    if (asset && isUsableMediaAsset(asset)) return true;
  }
  return false;
}

/** An opened letter, one recipient per source so the index range holds only opened letters. */
function openedLetters(recipient: "approver" | "requester"): Source {
  return async (ctx, pair, cursor) => {
    const recipientId = recipient === "approver" ? pair.approverId : pair.requesterId;
    const page = await ctx.db.query("letters")
      .withIndex("by_couple_id_recipient_user_id_deleted_at_state_delivered_at", (q) => q
        .eq("couple_id", pair.coupleId).eq("recipient_user_id", recipientId).eq("deleted_at", undefined).eq("state", "opened"))
      .paginate({ ...paged, cursor });
    const envelopes: string[] = [];
    for (const letter of page.page) {
      if (letter.author_user_id !== recipientId) envelopes.push(...letterEnvelopes(pair, letter));
    }
    return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
  };
}

function letterEnvelopes(pair: Pair, letter: Doc<"letters">): string[] {
  if (letter.moderation_status !== "visible" || !pair.users.has(letter.author_user_id) || !letter.content_revision) return [];
  const content = { author: letter.author_user_id, objects: [letter.id], revision: letter.content_revision };
  return ([["letter_body", letter.body], ["letter_template", letter.sealed_template]] as const).flatMap(([kind, value]) =>
    released(pair, value, { ...content, kind }) ?? []);
}

/**
 * Every letter the approver wrote to the requester, with its image, so the unopened ones open when
 * they arrive although the requester lost the key they were sealed with. An opened letter may be
 * listed twice, which the phone allows. Skipping it would miss one opened after `openedLetters` ran.
 * Only the approver's own letters: one the requester wrote would reach the approver's phone before
 * its time.
 */
const approverLetters: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("letters")
    .withIndex("by_couple_id_author_user_id_deleted_at_created_at_id", (q) => q
      .eq("couple_id", pair.coupleId).eq("author_user_id", pair.approverId).eq("deleted_at", undefined))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const letter of page.page) {
    if (letter.recipient_user_id !== pair.requesterId) continue;
    envelopes.push(...letterEnvelopes(pair, letter));
    const asset = letter.media_asset_id ? await getByUuid(ctx, "media_assets", letter.media_asset_id) : null;
    // Also requires that the letter is visible, and that the image belongs to its author and couple.
    if (asset?.reserved_parent_id === letter.id && await canReadMediaAsset(ctx, pair.approverId, asset)) {
      envelopes.push(...fileEnvelopes(pair, asset) ?? []);
    }
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** Profile photos follow the account and support files have their own audience.
 * A story leaves the Home ring after a day but stays in the couple's archive. */
const excludedPurposes = new Set(["profile_photo", "report_snapshot", "problem_report_screenshot"]);

async function isViewOnce(ctx: ReaderCtx, asset: Doc<"media_assets">) {
  if (asset.reserved_parent_kind !== "thread_message_media") return false;
  const message = await getByUuid(ctx, "thread_messages", asset.reserved_parent_id);
  return !message || message.view_once !== undefined;
}

/** A file's gated descriptor and description, or null when its descriptor names another file. The
 * caller decides that the file may be released. */
function fileEnvelopes(pair: Pair, asset: Doc<"media_assets">): string[] | null {
  if (!asset.encrypted_descriptor) return null;
  // Check the parent and file binding even when only an accessibility
  // description is gated. Ordinary story descriptors are already shared.
  try {
    requireOwnerDescriptor(asset, asset.encrypted_descriptor);
  } catch {
    return null;
  }
  const envelopes: string[] = [];
  const descriptor = released(pair, asset.encrypted_descriptor, {
    author: asset.owner_user_id, kind: `media_${asset.upload_purpose}`,
    objects: [[asset.id, asset.reserved_parent_id, asset.media_type].join(":")],
    revision: [asset.reserved_by_client_operation_id, asset.byte_size, asset.sha256].join(":"),
  });
  if (descriptor && asset.upload_purpose !== "story_photo") envelopes.push(descriptor);
  if (asset.upload_purpose === "exquisite_corpse_strip") return envelopes;
  const description = released(pair, asset.accessibility_text, {
    author: asset.owner_user_id, kind: "media_description",
    objects: asset.upload_purpose === "story_photo" ? [asset.reserved_parent_id] : [asset.id, asset.reserved_parent_id],
  });
  if (description) envelopes.push(description);
  return envelopes;
}

/** A file both partners may open now. The descriptor carries its key, the description its alt text. */
const mediaFiles: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("media_assets")
    .withIndex("by_couple_id_created_at", (q) => q.eq("couple_id", pair.coupleId))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const asset of page.page) {
    if (asset.couple_id !== pair.coupleId || !pair.users.has(asset.owner_user_id) ||
        asset.bucket === "report-snapshots" || excludedPurposes.has(asset.upload_purpose) ||
        !asset.encrypted_descriptor || await isViewOnce(ctx, asset)) continue;
    let readable = true;
    for (const userId of pair.users) readable &&= await canReadMediaAsset(ctx, userId, asset);
    if (!readable) continue;
    const file = fileEnvelopes(pair, asset);
    if (!file) continue;
    envelopes.push(...file);
    if (asset.upload_purpose === "widget_drawing_payload") {
      const revision = await getByUuid(ctx, "widget_drawing_revisions", asset.reserved_parent_id);
      const bounds = revision?.bounds as { accessibilityText?: unknown } | undefined;
      if (revision && revision.payload_media_asset_id === asset.id && revision.author_user_id === asset.owner_user_id &&
          revision.deleted_at === undefined && revision.moderation_status === "visible" && bounds) {
        const drawn = released(pair, bounds.accessibilityText, {
          author: asset.owner_user_id, kind: "media_description", objects: [revision.id],
        });
        if (drawn) envelopes.push(drawn);
      }
    }
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** Both words of a revealed round. Word tags never leave the server. */
const mindMeldWords: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("mind_meld_words")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", pair.coupleId))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const word of page.page) {
    if (!pair.users.has(word.user_id) || !word.word_revision) continue;
    const round = await getByUuid(ctx, "mind_meld_rounds", word.round_id);
    if (!round || round.couple_id !== pair.coupleId || round.game_id !== word.game_id || round.state !== "revealed") continue;
    const envelope = released(pair, word.sealed_word, {
      author: word.user_id, kind: "mind_meld_word", objects: [round.id], revision: word.word_revision,
    });
    if (envelope) envelopes.push(envelope);
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** The placer's spot once the guesser's sealed guess is stored. The spot table stays behind. */
const consensioSpots: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("consensio_rounds")
    .withIndex("by_couple_id_guessed_at_id", (q) => q.eq("couple_id", pair.coupleId).gt("guessed_at", ""))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const round of page.page) {
    if (round.retired_at || !round.guessed_at || typeof round.sealed_guess !== "string" || !round.content_revision ||
        round.placer_user_id === round.guesser_user_id || !pair.users.has(round.placer_user_id) ||
        !pair.users.has(round.guesser_user_id)) continue;
    const envelope = released(pair, round.sealed_spot, {
      author: round.placer_user_id, kind: "consensio_spot", objects: [round.id], revision: round.content_revision,
    });
    if (envelope) envelopes.push(envelope);
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** The sender's spot, place and date once guessed, while the round is kept. */
const guessMySpots: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("guess_my_spot_rounds")
    .withIndex("by_couple_id_deleted_at_guessed_at_id", (q) => q
      .eq("couple_id", pair.coupleId).eq("deleted_at", undefined).gt("guessed_at", ""))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const round of page.page) {
    if (round.retired_at || !round.guessed_at || round.deleted_at !== undefined || !round.spot_revision ||
        round.sender_user_id === round.guesser_user_id || !pair.users.has(round.sender_user_id) ||
        !pair.users.has(round.guesser_user_id)) continue;
    const envelope = released(pair, round.sealed_spot, {
      author: round.sender_user_id, kind: "guess_spot", objects: [round.id], revision: round.spot_revision,
    });
    if (envelope) envelopes.push(envelope);
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** A part's idea once its figure is finished, as `figureJson` shows it. */
const corpseIdeas: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("exquisite_corpse_parts")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", pair.coupleId))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const part of page.page) {
    if (!pair.users.has(part.drawer_user_id) || !part.idea_revision || !isPartIndex(part.part_index)) continue;
    const figure = await getByUuid(ctx, "exquisite_corpse_figures", part.figure_id);
    if (!figure || figure.finished_at === undefined || figure.couple_id !== pair.coupleId ||
        part.game_id !== figure.game_id || part.figure_number !== figure.number ||
        (part.part_index % 2 === 0) !== (part.drawer_user_id === figure.starter_user_id)) continue;
    const content = {
      author: part.drawer_user_id, objects: [`${figure.id}:${part.id}:${part.part_index}`], revision: part.idea_revision,
    };
    for (const [kind, value] of [["creature_idea_id", part.idea_id], ["creature_idea", part.idea_text]] as const) {
      const envelope = released(pair, value, { ...content, kind });
      if (envelope) envelopes.push(envelope);
    }
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** Both chilis and notes of a finished round. Tile openings and commitments are never history. */
const piccanteResults: Source = async (ctx, pair, cursor) => {
  const page = await ctx.db.query("piccante_results")
    .withIndex("by_couple_id_game_number", (q) => q.eq("couple_id", pair.coupleId))
    .paginate({ ...paged, cursor });
  const envelopes: string[] = [];
  for (const result of page.page) {
    const { state } = result;
    if (state.sealed !== true || state.phase !== "finished" || state.game_number !== result.game_number ||
        !pair.users.has(state.starter_user_id) || !pair.users.has(state.partner_user_id) ||
        state.starter_user_id === state.partner_user_id) continue;
    const objects = [piccanteObject(result.game_id, state.game_number)];
    for (const entry of state.chilis) {
      if (!entry.sealed || !pair.users.has(entry.user_id)) continue;
      const content = { author: entry.user_id, objects, revision: entry.sealed.revision };
      for (const [kind, value] of [["piccante_chili", entry.sealed.chili], ["piccante_note", entry.sealed.note]] as const) {
        const envelope = released(pair, value, { ...content, kind });
        if (envelope) envelopes.push(envelope);
      }
    }
  }
  return { envelopes, isDone: page.isDone, continueCursor: page.continueCursor };
};

/** Append only. A source's position is part of every cursor a client may hold. */
const sources: readonly Source[] = [
  dailyAnswers, openedLetters("approver"), openedLetters("requester"), mediaFiles,
  mindMeldWords, consensioSpots, guessMySpots, corpseIdeas, piccanteResults, approverLetters,
];

const cursorFormat = /^rh1\.(\d{1,2})\.([\s\S]{1,4096})$/;

function parseCursor(cursor: string | null): { source: number; position: string | null } {
  if (cursor === null) return { source: 0, position: null };
  const match = typeof cursor === "string" ? cursorFormat.exec(cursor) : null;
  const source = match ? Number(match[1]) : NaN;
  if (!match || !(source < sources.length) || String(source) !== match[1]) return refuseEncryption();
  return { source, position: match[2] === "-" ? null : match[2]! };
}

async function currentPair(ctx: ReaderCtx, coupleId: string, approverId: string, requesterId: string): Promise<Pair> {
  const [couple, members] = await Promise.all([getByUuid(ctx, "couples", coupleId), listActiveMembers(ctx, coupleId)]);
  const ids = members.map((member) => member.user_id);
  if (!couple || couple.status !== "active" || approverId === requesterId || ids.length !== 2 ||
      !ids.includes(approverId) || !ids.includes(requesterId) || await hasRelationshipBlock(ctx, couple.pair_id)) {
    return refuseEncryption();
  }
  const epochs = await ctx.db.query("encryption_epochs")
    .withIndex("by_couple_generation", (q) => q.eq("couple_id", coupleId)).take(256);
  const archives = new Map<string, Map<string, string>>();
  for (const epoch of epochs) {
    if (epoch.couple_id !== coupleId || !epoch.accepted_by) continue;
    const other = epoch.creator_id === approverId ? requesterId : epoch.creator_id === requesterId ? approverId : null;
    if (!other) continue;
    archives.set(epoch.id, new Map([[epoch.creator_id, epoch.creator_archive_id], [other, epoch.partner_archive_id]]));
  }
  return { coupleId, approverId, requesterId, users: new Set([approverId, requesterId]), archives };
}

/**
 * Call only from a query that authenticated one of the two partners and passed `checkedRequest` for a
 * `released` request in the current accepted epoch. Runs one `.paginate()`, so the caller must not.
 * Envelope signatures are not checked here: the approving phone verifies each one before it signs.
 */
export async function releasedHistoryPage(
  ctx: ReaderCtx,
  options: { coupleId: string; approverId: string; requesterId: string; cursor: string | null },
): Promise<{ envelopes: string[]; cursor: string | null }> {
  const { source, position } = parseCursor(options.cursor);
  const pair = await currentPair(ctx, options.coupleId, options.approverId, options.requesterId);
  const page = await sources[source]!(ctx, pair, position);
  const next = page.isDone ? (source + 1 < sources.length ? `rh1.${source + 1}.-` : null)
    : `rh1.${source}.${page.continueCursor}`;
  return { envelopes: page.envelopes, cursor: next };
}
