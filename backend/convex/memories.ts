import { readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { mutation } from "./lib/functions";
import { canAccessCoupleContent, getCurrentEntitledCoupleId, isActiveCoupleMember } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { getByUuid, withTouch, withUpdatedAt } from "./lib/db";
import { encryptionRequired } from "./lib/encryption";
import { checkViolation, fail, uniqueViolation } from "./lib/errors";
import { dateArg, newUuid, optionalTimestampArg, optionalUuidArg, uuidArg } from "./lib/ids";
import { queueMemoryMediaAssetsIfOrphaned } from "./lib/mediaOrphans";
import { enqueueMemoryCreatedNotification } from "./lib/notifications";
import { consumeRateLimit } from "./lib/rateLimits";
import { deleteReactionsOf } from "./lib/reactions";
import { tombstoneReportTargets } from "./lib/reports";
import { applyCoupleActivity } from "./lib/streaks";
import { deleteThreadOfSubject } from "./lib/threadSubjects";
import { jsonbByteLength } from "./lib/json";
import { btrimToNull, charLength } from "./lib/text";
import { nowIso } from "./lib/time";
import { isUsableMediaAsset, MEDIA_DESCRIPTION_MAX_LENGTH } from "./lib/mediaAssetState";
import { mediaDescription, requireMediaProtection } from "./lib/mediaEncryption";
import { NO_PLACE, placeArg, placeView, protectedPlace, type StoredPlace } from "./lib/places";
import { protectedText, type TextProtection } from "./lib/planProtection";
import { coupleChatThread } from "./lib/threadSubjects";
import { liveCallOfCouple } from "./lib/calls";
import { QuestionContentReader, visibleAnswersOf } from "./lib/dailyQuestions";

const nullableUuidArray = v.optional(v.union(v.null(), v.array(v.string())));

const MOTION_NOT_USABLE = "memory motion asset is not usable";

const MAX_NOTE_CODE_POINTS = 4000;

/** Port of `internal.normalize_memory_title`. */
export function normalizeMemoryTitle(title: string | null | undefined): string {
  const normalized = btrimToNull(title);
  if (normalized === null) return fail("23514", "memory title is required");
  if (charLength(normalized) > MAX_TITLE_CODE_POINTS) return fail("23514", "memory title is too long");
  return normalized;
}

/** Port of `internal.normalize_memory_note_body`. */
export function normalizeMemoryNoteBody(body: string | null | undefined): string {
  const normalized = btrimToNull(body);
  if (normalized === null) return fail("23514", "memory note body is required");
  if (charLength(normalized) > MAX_NOTE_CODE_POINTS) return fail("23514", "memory note body is too long");
  return normalized;
}

const MAX_TITLE_CODE_POINTS = 160;

/** How a write protects its text, decided before deduplication. Legacy accounts get the plaintext rules. */
async function memoryProtection(ctx: ReaderCtx, userId: string): Promise<TextProtection & { revision: string }> {
  const encrypted = await encryptionRequired(ctx, userId);
  return { encrypted, userId, coupleId: encrypted ? await getCurrentEntitledCoupleId(ctx, userId) : "", revision: "" };
}

/** A title for the memory `memoryId`: an envelope sealed for this operation, or legacy plaintext. */
const memoryTitle = (ctx: ReaderCtx, protection: TextProtection & { revision: string }, title: string, memoryId: string) =>
  protectedText(ctx, protection, title, {
    kind: "memory_title", object: memoryId, revision: protection.revision, maxCodePoints: MAX_TITLE_CODE_POINTS,
  }, normalizeMemoryTitle);

/** The caller's note on the memory `memoryId`, bound to the memory so it cannot move to another one. */
const memoryNoteBody = (ctx: ReaderCtx, protection: TextProtection & { revision: string }, body: string, memoryId: string) =>
  protectedText(ctx, protection, body, {
    kind: "memory_note", object: memoryId, revision: protection.revision, maxCodePoints: MAX_NOTE_CODE_POINTS,
  }, normalizeMemoryNoteBody);

/** Port of `assert_memory_member_allowed`. */
export async function assertMemoryMemberAllowed(
  ctx: ReaderCtx,
  coupleId: string,
  createdByUserId: string,
  lastEditedByUserId: string,
): Promise<void> {
  if (createdByUserId === lastEditedByUserId) {
    if (!(await isActiveCoupleMember(ctx, createdByUserId, coupleId))) {
      fail("23514", "memory users must be active couple members");
    }
    return;
  }
  const [creatorOk, editorOk] = await Promise.all([
    isActiveCoupleMember(ctx, createdByUserId, coupleId),
    isActiveCoupleMember(ctx, lastEditedByUserId, coupleId),
  ]);
  if (!creatorOk || !editorOk) {
    fail("23514", "memory users must be active couple members");
  }
}

/** Port of `assert_memory_note_allowed`. */
export async function assertMemoryNoteAllowed(ctx: ReaderCtx, memoryId: string, userId: string): Promise<void> {
  const memory = await getByUuid(ctx, "memories", memoryId);
  if (
    !memory ||
    memory.deleted_at !== undefined ||
    memory.moderation_status !== "visible" ||
    !(await isActiveCoupleMember(ctx, userId, memory.couple_id))
  ) {
    fail("23514", "memory note user must be an active memory couple member");
  }
}

/** The files of a memory_media row: its photo or video, and a Live Photo's clip. */
export function memoryMediaAssetIds(link: Pick<Doc<"memory_media">, "media_asset_id" | "motion_media_asset_id">): string[] {
  return link.motion_media_asset_id === undefined ? [link.media_asset_id] : [link.media_asset_id, link.motion_media_asset_id];
}

/** Port of `assert_memory_media_allowed`. */
export async function assertMemoryMediaAllowed(
  ctx: ReaderCtx,
  row: { id: string; memory_id: string; media_asset_id: string; motion_media_asset_id?: string; owner_user_id: string },
  preloaded?: {
    memory?: Doc<"memories"> | null;
    asset?: Doc<"media_assets"> | null;
    motion?: Doc<"media_assets"> | null;
  },
): Promise<void> {
  const [memory, asset, motion] = await Promise.all([
    preloaded && "memory" in preloaded ? Promise.resolve(preloaded.memory ?? null) : getByUuid(ctx, "memories", row.memory_id),
    preloaded && "asset" in preloaded ? Promise.resolve(preloaded.asset ?? null) : getByUuid(ctx, "media_assets", row.media_asset_id),
    row.motion_media_asset_id === undefined
      ? Promise.resolve(null)
      : preloaded && "motion" in preloaded
        ? Promise.resolve(preloaded.motion ?? null)
        : getByUuid(ctx, "media_assets", row.motion_media_asset_id),
  ]);
  if (!memory || memory.deleted_at !== undefined || memory.moderation_status !== "visible") {
    fail("23503", "visible memory was not found for media attachment");
  }
  if (
    !asset ||
    asset.owner_user_id !== row.owner_user_id ||
    asset.couple_id !== memory.couple_id ||
    asset.reserved_parent_kind !== "memory_media" ||
    asset.reserved_parent_id !== row.id ||
    !["memory_photo", "voice_note"].includes(asset.upload_purpose) ||
    !["image", "video", "voice"].includes(asset.media_type) ||
    !isUsableMediaAsset(asset)
  ) {
    fail("23514", "memory media asset is not usable");
  }
  if (row.motion_media_asset_id === undefined) return;
  if (
    asset.media_type !== "image" ||
    !motion ||
    motion.owner_user_id !== row.owner_user_id ||
    motion.couple_id !== memory.couple_id ||
    motion.reserved_parent_kind !== "memory_media" ||
    motion.reserved_parent_id !== row.id ||
    motion.upload_purpose !== "memory_photo" ||
    motion.media_type !== "video" ||
    !isUsableMediaAsset(motion)
  ) {
    fail("23514", MOTION_NOT_USABLE);
  }
}

/**
 * Inserts a memories row. Runs `assert_memory_member_allowed` first and the
 * `enqueue_memory_created_notification` trigger after. A memory of a call sends no push, because
 * the partner was in the call and saw the photo being taken, and neither does one with `notify` off.
 */
export async function insertMemory(
  ctx: WriterCtx,
  row: {
    id: string;
    couple_id: string;
    title: string;
    title_revision?: string;
    title_object?: string;
    memory_date: string;
    visit_id?: string;
    call_id?: string;
    created_by_user_id: string;
    last_edited_by_user_id: string;
  } & Partial<StoredPlace>,
  notify = true,
): Promise<Doc<"memories">> {
  await assertMemoryMemberAllowed(ctx, row.couple_id, row.created_by_user_id, row.last_edited_by_user_id);
  if (await getByUuid(ctx, "memories", row.id)) uniqueViolation("memories_pkey");
  const now = nowIso();
  const docId = await ctx.db.insert("memories", {
    ...row,
    revision: 1,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  const memory = (await ctx.db.get(docId))!;
  if (notify && memory.call_id === undefined) await enqueueMemoryCreatedNotification(ctx, memory);
  return memory;
}

/**
 * Patches a memory: the `touch_updated_at_and_revision` trigger plus the
 * `assert_memory_member_allowed` check on the editor. Returns the patched row.
 */
export async function patchMemory(
  ctx: WriterCtx,
  memory: Doc<"memories">,
  patch: {
    title?: string;
    title_revision?: string;
    title_object?: string;
    memory_date?: string;
    last_edited_by_user_id: string;
    deleted_at?: string;
  },
): Promise<Doc<"memories">> {
  await assertMemoryMemberAllowed(ctx, memory.couple_id, memory.created_by_user_id, patch.last_edited_by_user_id);
  await ctx.db.patch(memory._id, withTouch(memory, patch));
  return (await ctx.db.get(memory._id))!;
}

/**
 * Moves a memory's `updated_at` forward without a revision bump, because
 * `get_memories` pages by that column and a changed note or photo must reach the
 * partner's phone. Call it after changing a note or a photo link of an existing memory.
 */
export async function touchMemoryForSync(ctx: WriterCtx, memoryId: string): Promise<void> {
  const memory = await getByUuid(ctx, "memories", memoryId);
  if (memory) await ctx.db.patch(memory._id, withUpdatedAt({}));
}

export async function insertMemoryNote(
  ctx: WriterCtx,
  row: { memory_id: string; user_id: string; body: string; body_revision?: string },
): Promise<Doc<"memory_notes">> {
  await assertMemoryNoteAllowed(ctx, row.memory_id, row.user_id);
  const existing = await ctx.db
    .query("memory_notes")
    .withIndex("by_memory_id_user_id", (q) => q.eq("memory_id", row.memory_id).eq("user_id", row.user_id))
    .first();
  if (existing) uniqueViolation("memory_notes_memory_user_unique");
  const now = nowIso();
  const docId = await ctx.db.insert("memory_notes", {
    id: newUuid(),
    ...row,
    revision: 1,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  return (await ctx.db.get(docId))!;
}

export async function insertMemoryMedia(
  ctx: WriterCtx,
  row: {
    id: string;
    memory_id: string;
    media_asset_id: string;
    motion_media_asset_id?: string;
    call_id?: string;
    owner_user_id: string;
    sort_order: number;
  },
  preloaded?: {
    memory?: Doc<"memories"> | null;
    asset?: Doc<"media_assets"> | null;
    motion?: Doc<"media_assets"> | null;
  },
): Promise<void> {
  await assertMemoryMediaAllowed(ctx, row, preloaded);
  if (row.sort_order < 1) {
    checkViolation("memory_media", "memory_media_sort_order_check");
  }
  if (await getByUuid(ctx, "memory_media", row.id)) uniqueViolation("memory_media_pkey");
  const sameAsset = await ctx.db
    .query("memory_media")
    .withIndex("by_memory_id_media_asset_id", (q) =>
      q.eq("memory_id", row.memory_id).eq("media_asset_id", row.media_asset_id),
    )
    .first();
  if (sameAsset) uniqueViolation("memory_media_memory_asset_unique");
  const sameSlot = await ctx.db
    .query("memory_media")
    .withIndex("by_memory_id_owner_user_id_sort_order", (q) =>
      q.eq("memory_id", row.memory_id).eq("owner_user_id", row.owner_user_id).eq("sort_order", row.sort_order),
    )
    .collect();
  if (sameSlot.some((link) => link.deleted_at === undefined)) {
    uniqueViolation("memory_media_active_owner_sort_order_idx");
  }
  const now = nowIso();
  await ctx.db.insert("memory_media", {
    ...row,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
}

/**
 * Counts an edit of a memory toward the streak for the editor's day. One event per memory, editor
 * and couple day, so more edits that day add nothing.
 */
async function recordMemoryEdit(ctx: WriterCtx, userId: string, memory: Doc<"memories">): Promise<void> {
  const now = nowIso();
  const coupleDayId = await getOrCreateCoupleDayAt(ctx, memory.couple_id, now);
  await applyCoupleActivity(ctx, {
    couple_id: memory.couple_id,
    user_id: userId,
    couple_day_id: coupleDayId,
    activity_kind: "memory_updated",
    occurred_at: now,
    dedupe_key: `memory_updated:${memory.id}:${userId}:${coupleDayId}`,
    metadata: { memory_id: memory.id },
  });
}

/** The memory, if the caller may write to it. Fails with 42501 otherwise. */
async function requireWritableMemory(ctx: ReaderCtx, userId: string, memoryId: string): Promise<Doc<"memories">> {
  const memory = await getByUuid(ctx, "memories", memoryId);
  if (
    !memory ||
    memory.deleted_at !== undefined ||
    memory.moderation_status !== "visible" ||
    !(await canAccessCoupleContent(ctx, userId, memory.couple_id))
  ) {
    return fail("42501", "active entitled memory access is required");
  }
  return memory;
}

/** The highest sort order of `userId`'s media on the memory. */
async function maxOwnSortOrder(ctx: ReaderCtx, memoryId: string, userId: string): Promise<number> {
  const last = await ctx.db
    .query("memory_media")
    .withIndex("by_memory_id_owner_user_id_sort_order", (q) => q.eq("memory_id", memoryId).eq("owner_user_id", userId))
    .order("desc")
    .first();
  return last?.sort_order ?? 0;
}

/**
 * The most photos, videos and voice notes one memory holds, both partners together. A trip with
 * hundreds of photos fits, and `get_memories` can still read a memory in one call.
 */
export const MAX_MEMORY_MEDIA = 500;

/** The memory's shown media links. Removed ones are deleted rows, and hidden ones stay out. */
async function liveMemoryMedia(ctx: ReaderCtx, memoryId: string, limit = MAX_MEMORY_MEDIA) {
  return await ctx.db
    .query("memory_media")
    .withIndex("by_memory_id_moderation_status_deleted_at", (q) =>
      q.eq("memory_id", memoryId).eq("moderation_status", "visible").eq("deleted_at", undefined))
    .take(limit);
}

/**
 * Port of `internal.attach_memory_media_assets`. Returns the new memory_media ids. Each motion asset
 * makes a Live Photo of the one photo in `mediaIds` reserved for the same memory_media row.
 */
async function attachMemoryMediaAssets(
  ctx: WriterCtx,
  userId: string,
  memoryId: string,
  mediaIds: string[],
  motionIds: string[],
  callId?: string,
  preloadedMemory?: Doc<"memories">,
): Promise<string[]> {
  if (mediaIds.length === 0 && motionIds.length === 0) return [];
  if (new Set(mediaIds).size !== mediaIds.length) fail("23514", "memory media asset ids must be unique");
  if (new Set(motionIds).size !== motionIds.length) fail("23514", "memory motion asset ids must be unique");

  const memory = preloadedMemory ?? (await requireWritableMemory(ctx, userId, memoryId));
  const [live, maxSortOrder, loadedMedia, loadedMotions] = await Promise.all([
    liveMemoryMedia(ctx, memory.id, MAX_MEMORY_MEDIA + 1),
    maxOwnSortOrder(ctx, memory.id, userId),
    Promise.all(mediaIds.map((assetId) => getByUuid(ctx, "media_assets", assetId))),
    Promise.all(motionIds.map((motionId) => getByUuid(ctx, "media_assets", motionId))),
  ]);
  if (live.length + mediaIds.length > MAX_MEMORY_MEDIA) {
    fail("23514", `a memory can hold at most ${MAX_MEMORY_MEDIA} photos`);
  }

  const assets: Doc<"media_assets">[] = [];
  for (const asset of loadedMedia) {
    if (
      !asset ||
      asset.owner_user_id !== userId ||
      asset.couple_id !== memory.couple_id ||
      asset.reserved_parent_kind !== "memory_media" ||
      !["memory_photo", "voice_note"].includes(asset.upload_purpose) ||
      !["image", "video", "voice"].includes(asset.media_type) ||
      !isUsableMediaAsset(asset)
    ) {
      return fail("23514", "memory media asset is not usable");
    }
    await requireMediaProtection(ctx, userId, asset);
    assets.push(asset);
  }
  for (const motion of loadedMotions) {
    if (motion) await requireMediaProtection(ctx, userId, motion);
  }
  const mediaIdSet = new Set(mediaIds);
  // insertMemoryMedia checks the rest of the motion asset against its row.
  const motionByRow = new Map<string, Doc<"media_assets">>();
  for (let i = 0; i < motionIds.length; i += 1) {
    const motionId = motionIds[i]!;
    const motion = loadedMotions[i] ?? null;
    const rowId = motion?.reserved_parent_id;
    const stills = assets.filter((asset) => asset.media_type === "image" && asset.reserved_parent_id === rowId);
    if (!motion || rowId === undefined || mediaIdSet.has(motionId) || stills.length !== 1 || motionByRow.has(rowId)) {
      return fail("23514", MOTION_NOT_USABLE);
    }
    motionByRow.set(rowId, motion);
  }

  const inserted: string[] = [];
  for (const [index, asset] of assets.entries()) {
    const motion = motionByRow.get(asset.reserved_parent_id);
    await insertMemoryMedia(
      ctx,
      {
        id: asset.reserved_parent_id,
        memory_id: memory.id,
        media_asset_id: asset.id,
        ...(motion === undefined ? {} : { motion_media_asset_id: motion.id }),
        ...(callId === undefined ? {} : { call_id: callId }),
        owner_user_id: userId,
        sort_order: maxSortOrder + 1 + index,
      },
      { memory, asset, motion: motion ?? null },
    );
    inserted.push(asset.reserved_parent_id);
  }
  await ctx.db.patch(memory._id, withUpdatedAt({}));
  return inserted;
}

/** Fails with 42501 when `callId` names a live or ended call belonging to another couple. */
async function assertCallBelongsToCouple(ctx: ReaderCtx, coupleId: string, callId: string): Promise<void> {
  const live = await getByUuid(ctx, "calls", callId);
  if (live && live.couple_id !== coupleId) fail("42501", "call belongs to another couple");
  const ended = await getByUuid(ctx, "thread_messages", callId);
  if (ended?.call && ended.couple_id !== coupleId) fail("42501", "call belongs to another couple");
}

/** The visible memory the couple made for `callId`, if there is one. */
async function callMemory(ctx: ReaderCtx, coupleId: string, callId: string): Promise<Doc<"memories"> | null> {
  const memories = await ctx.db
    .query("memories")
    .withIndex("by_couple_id_call_id", (q) => q.eq("couple_id", coupleId).eq("call_id", callId))
    .collect();
  return memories.find((memory) => memory.deleted_at === undefined && memory.moderation_status === "visible") ?? null;
}

/**
 * A call that starts within this long of the couple's last call ending keeps that call's memory, so
 * a dropped call and its call back make one memory, and a call hours later makes its own.
 */
const CALL_MEMORY_GAP_MS = 60 * 60_000;
/** How many couple chat messages the search for an earlier call reads at most. */
const CALL_MEMORY_SEARCH_LIMIT = 500;

/** When `callId` was answered, from its live row or, once it ended, from its row in the couple chat. */
async function callStartMs(ctx: ReaderCtx, coupleId: string, callId: string): Promise<number | null> {
  const live = await getByUuid(ctx, "calls", callId);
  if (live) return live.couple_id === coupleId ? Date.parse(live.answered_at ?? live.created_at) : null;
  const ended = await getByUuid(ctx, "thread_messages", callId);
  if (ended?.couple_id !== coupleId || ended.call?.outcome !== "completed") return null;
  return Date.parse(ended.created_at) - (ended.call.duration_seconds ?? 0) * 1000;
}

/**
 * The memory of the couple's call that ended less than `CALL_MEMORY_GAP_MS` before `callId` started.
 * Calls chain, so a call back after a call back still finds the first call's memory. Missed calls
 * have no photos and are passed over.
 */
async function earlierCallMemory(ctx: ReaderCtx, coupleId: string, callId: string): Promise<Doc<"memories"> | null> {
  let start = await callStartMs(ctx, coupleId, callId);
  const thread = await coupleChatThread(ctx, coupleId);
  if (start === null || !thread) return null;
  const before = new Date(start).toISOString();
  const messages = ctx.db
    .query("thread_messages")
    .withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", thread.id).lt("created_at", before))
    .order("desc");
  let read = 0;
  for await (const message of messages) {
    const endedAt = Date.parse(message.created_at);
    if (start - endedAt > CALL_MEMORY_GAP_MS || ++read > CALL_MEMORY_SEARCH_LIMIT) return null;
    if (message.call?.outcome !== "completed" || message.id === callId) continue;
    const memory = await callMemory(ctx, coupleId, message.id);
    if (memory) return memory;
    start = endedAt - (message.call.duration_seconds ?? 0) * 1000;
  }
  return null;
}

/**
 * The memory of the couple's call that started less than `CALL_MEMORY_GAP_MS` after `callId` ended,
 * chained the same way, or of the call that runs now. A photo that waited on a phone while the
 * partner's photo of the call back reached the server first then joins the call back's memory.
 */
async function laterCallMemory(ctx: ReaderCtx, coupleId: string, callId: string): Promise<Doc<"memories"> | null> {
  const ended = await getByUuid(ctx, "thread_messages", callId);
  if (ended?.couple_id !== coupleId || ended.call?.outcome !== "completed") return null;
  let end = Date.parse(ended.created_at);
  const messages = ctx.db
    .query("thread_messages")
    .withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", ended.thread_id).gt("created_at", ended.created_at))
    .order("asc");
  let read = 0;
  for await (const message of messages) {
    if (++read > CALL_MEMORY_SEARCH_LIMIT) return null;
    if (message.call?.outcome !== "completed") continue;
    // Calls of a couple never overlap, so the next call row is the next call.
    const endedAt = Date.parse(message.created_at);
    if (endedAt - (message.call.duration_seconds ?? 0) * 1000 - end > CALL_MEMORY_GAP_MS) return null;
    const memory = await callMemory(ctx, coupleId, message.id);
    if (memory) return memory;
    end = endedAt;
  }
  const live = await liveCallOfCouple(ctx, coupleId);
  if (!live || Date.parse(live.answered_at ?? live.created_at) - end > CALL_MEMORY_GAP_MS) return null;
  return await callMemory(ctx, coupleId, live.id);
}

/** The visible memory the couple made for `visitId`, if there is one. */
async function visitMemory(ctx: ReaderCtx, coupleId: string, visitId: string): Promise<Doc<"memories"> | null> {
  const memories = await ctx.db
    .query("memories")
    .withIndex("by_couple_id_visit_id", (q) => q.eq("couple_id", coupleId).eq("visit_id", visitId))
    .collect();
  return memories.find((memory) => memory.deleted_at === undefined && memory.moderation_status === "visible") ?? null;
}

/**
 * Adds a second partner's new memory for a visit to the memory the visit already has: their
 * photos, and their note, with their title on top when it differs, so nothing they typed is
 * lost. The memory takes their place when it has none. Returns false and writes nothing when it
 * doesn't fit, because they already have a note there or the note would be too long.
 */
async function joinVisitMemory(
  ctx: WriterCtx,
  userId: string,
  memory: Doc<"memories">,
  input: { title: string; noteBody: string | null; mediaIds: string[]; motionIds: string[]; place: StoredPlace | null },
  encrypted: boolean,
): Promise<boolean> {
  // Sealed titles cannot be compared here. Leave the second memory intact if the author
  // already wrote a note. Otherwise the phone reseals the contribution for the joined ID.
  const parts = encrypted ? [] : [input.title === memory.title ? null : input.title, input.noteBody];
  const note = parts.filter((part) => part !== null).join("\n\n") || null;
  if (encrypted || note !== null) {
    if (note !== null && charLength(note) > MAX_NOTE_CODE_POINTS) return false;
    const ownNote = await ctx.db
      .query("memory_notes")
      .withIndex("by_memory_id_user_id", (q) => q.eq("memory_id", memory.id).eq("user_id", userId))
      .first();
    if (ownNote) return false;
  }

  if (note !== null) await insertMemoryNote(ctx, { memory_id: memory.id, user_id: userId, body: note });
  await attachMemoryMediaAssets(ctx, userId, memory.id, input.mediaIds, input.motionIds);
  const place = memory.place === undefined && input.place?.place !== undefined
    ? { place: input.place.place, last_edited_by_user_id: userId }
    : {};
  await ctx.db.patch(memory._id, withUpdatedAt(place));
  return true;
}

/**
 * Saves a new memory and returns its id. With `p_visit_id` the memory belongs to that visit of the
 * caller's couple, and a visit of another couple fails with `42501`. A visit that was deleted, or
 * whose save hasn't arrived yet, still gets the memory, so a save that waited offline keeps its
 * photos. When the visit already has a memory, the new one joins it (`joinVisitMemory`) and this
 * returns that memory's id, so partners who both save one at the same time end with one memory.
 *
 * With `p_call_id` the memory holds photos from that call, and a call of another couple fails with
 * `42501`. Both phones ask for the same memory id for a call. When the call already has a memory,
 * or is within an hour of an earlier or later call that has one (`earlierCallMemory`,
 * `laterCallMemory`), the photos join it and this returns its id. When the id is taken by a memory that was deleted, the photos get a
 * new memory with a new id.
 */
export const create_memory = mutation({
  args: {
    p_memory_id: v.string(),
    p_title: v.string(),
    p_memory_date: v.string(),
    p_note_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableUuidArray,
    p_motion_asset_ids: v.optional(v.array(v.string())),
    p_place: placeArg,
    p_visit_id: v.optional(v.union(v.null(), v.string())),
    p_keep_separate: v.optional(v.boolean()),
    p_call_id: v.optional(v.union(v.null(), v.string())),
    ...clientOperationArgs,
  },
  handler: async (ctx, args): Promise<string> => {
    const userId = await requireUserId(ctx);
    const memoryId = uuidArg(args.p_memory_id);
    const memoryDate = dateArg(args.p_memory_date);
    // The day stays readable: the timeline pages and the anniversary recap count by it.
    const protection = { ...(await memoryProtection(ctx, userId)), revision: uuidArg(args.p_client_operation_id) };
    const { encrypted } = protection;
    const title = await memoryTitle(ctx, protection, args.p_title, memoryId);
    const noteBody = encrypted
      ? (args.p_note_body == null ? null : await memoryNoteBody(ctx, protection, args.p_note_body, memoryId))
      : btrimToNull(args.p_note_body);
    if (!encrypted && noteBody !== null && charLength(noteBody) > MAX_NOTE_CODE_POINTS) {
      fail("23514", "memory note body is too long");
    }
    const place = await protectedPlace(ctx, args.p_place, {
      encrypted, owner: "memory", userId, coupleId: protection.coupleId, kind: "memory_place", object: memoryId,
      revision: protection.revision,
    });
    const mediaIds = (args.p_media_asset_ids ?? []).map(uuidArg);
    const motionIds = (args.p_motion_asset_ids ?? []).map(uuidArg);
    if (noteBody === null && mediaIds.length === 0) fail("23514", "memory must include a note or media");
    const visitId = optionalUuidArg(args.p_visit_id);
    const callId = optionalUuidArg(args.p_call_id);
    if (args.p_keep_separate !== undefined && (!encrypted || visitId === undefined)) {
      fail("22023", "only a protected visit memory can request a separate note");
    }
    if (callId !== undefined && (noteBody !== null || visitId !== undefined)) {
      fail("22023", "a memory of a call holds only photos");
    }

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "create_memory",
        scope: "memories",
        request: [
          "create_memory", memoryId, title, memoryDate, noteBody ?? "", mediaIds, place, visitId ?? "", callId ?? "",
          motionIds, ...(args.p_keep_separate ? [true] : []),
        ],
      }),
      async () => {
        await consumeRateLimit(ctx, "memoryCreate", userId);
        const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
        const recordActivity = async (storedId: string) => {
          const now = nowIso();
          await applyCoupleActivity(ctx, {
            couple_id: coupleId,
            user_id: userId,
            couple_day_id: await getOrCreateCoupleDayAt(ctx, coupleId, now),
            activity_kind: "memory_created",
            occurred_at: now,
            dedupe_key: `memory_created:${memoryId}`,
            metadata: { memory_id: storedId },
          });
          return { memory_id: storedId };
        };
        if (visitId !== undefined) {
          const visit = await getByUuid(ctx, "visits", visitId);
          if (visit && visit.couple_id !== coupleId) fail("42501", "visit belongs to another couple");
          const joined = args.p_keep_separate ? null : await visitMemory(ctx, coupleId, visitId);
          if (joined && (await joinVisitMemory(ctx, userId, joined, { title, noteBody, mediaIds, motionIds, place }, encrypted))) {
            return await recordActivity(joined.id);
          }
        }
        let insertedId = memoryId;
        if (callId !== undefined) {
          await assertCallBelongsToCouple(ctx, coupleId, callId);
          const joined =
            (await callMemory(ctx, coupleId, callId)) ??
            (await earlierCallMemory(ctx, coupleId, callId)) ??
            (await laterCallMemory(ctx, coupleId, callId));
          if (joined) {
            await attachMemoryMediaAssets(ctx, userId, joined.id, mediaIds, motionIds, callId);
            await recordMemoryEdit(ctx, userId, joined);
            return { memory_id: joined.id };
          }
          if (await getByUuid(ctx, "memories", memoryId)) {
            // Both phones can choose the same id for a call whose earlier
            // memory was hidden. Only the signed creation revision can be
            // the replacement id, so a reader can verify either destination.
            insertedId = encrypted ? protection.revision : newUuid();
          }
        }
        // A place sealed for the old id cannot follow. Call memories have none.
        const moved = encrypted && insertedId !== memoryId;
        const createdMemory = await insertMemory(ctx, {
          id: insertedId,
          couple_id: coupleId,
          title,
          ...(encrypted && { title_revision: protection.revision.toLowerCase() }),
          ...(moved && { title_object: memoryId }),
          memory_date: memoryDate,
          ...(place === null || moved ? {} : place),
          ...(visitId === undefined ? {} : { visit_id: visitId }),
          ...(callId === undefined ? {} : { call_id: callId }),
          created_by_user_id: userId,
          last_edited_by_user_id: userId,
        });
        if (noteBody !== null) {
          await insertMemoryNote(ctx, {
            memory_id: insertedId, user_id: userId, body: noteBody,
            ...(encrypted && { body_revision: protection.revision.toLowerCase() }),
          });
        }
        await attachMemoryMediaAssets(ctx, userId, insertedId, mediaIds, motionIds, callId, createdMemory);
        return await recordActivity(insertedId);
      },
    );
    return stored.memory_id;
  },
});

export const update_memory = mutation({
  args: {
    p_memory_id: v.string(),
    p_expected_revision: v.number(),
    p_photo_descriptions: v.optional(v.array(v.object({ media_asset_id: v.string(), text: v.string() }))),
    p_title: v.string(),
    p_memory_date: v.string(),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (!(args.p_expected_revision >= 1)) fail("23514", "expected memory revision is required");
    const memoryDate = dateArg(args.p_memory_date);
    const memoryId = uuidArg(args.p_memory_id);
    const protection = { ...(await memoryProtection(ctx, userId)), revision: uuidArg(args.p_client_operation_id) };
    const title = await memoryTitle(ctx, protection, args.p_title, memoryId);
    const descriptions = args.p_photo_descriptions ?? [];
    if (descriptions.length > MAX_MEMORY_MEDIA) fail("23514", "too many photo descriptions");
    if (new Set(descriptions.map((description) => uuidArg(description.media_asset_id))).size !== descriptions.length) {
      fail("23514", "photo descriptions must name each photo once");
    }
    // An edited description is sealed for its photo's asset id and this operation, like a chat photo's.
    const describedTexts = await Promise.all(descriptions.map((description) => description.text === "" ? "" : mediaDescription(ctx, description.text, {
      userId, coupleId: protection.encrypted ? protection.coupleId : null, object: uuidArg(description.media_asset_id),
      revision: protection.revision, encrypted: protection.encrypted,
    })));

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "update_memory",
        scope: "memories",
        request: ["update_memory", memoryId, args.p_expected_revision, title, memoryDate, args.p_photo_descriptions ?? []],
      }),
      async () => {
        const memory = await requireWritableMemory(ctx, userId, memoryId);
        if (memory.revision !== args.p_expected_revision) fail("40001", "memory revision conflict");
        await consumeRateLimit(ctx, "contentEdit", userId);
        for (const [index, description] of descriptions.entries()) {
          const assetId = uuidArg(description.media_asset_id);
          const link = await ctx.db.query("memory_media")
            .withIndex("by_memory_id_media_asset_id", (q) => q.eq("memory_id", memoryId).eq("media_asset_id", assetId)).unique();
          const asset = await getByUuid(ctx, "media_assets", assetId);
          if (!link || link.owner_user_id !== userId || link.deleted_at !== undefined || !asset ||
              asset.owner_user_id !== userId || asset.deleted_at !== undefined) fail("42501", "photo description is not writable");
          const text = describedTexts[index]!;
          await ctx.db.patch(asset._id, withUpdatedAt({ accessibility_text: text || undefined }));
        }
        const updated = await patchMemory(ctx, memory, {
          title,
          title_revision: protection.encrypted ? protection.revision.toLowerCase() : undefined,
          title_object: undefined,
          memory_date: memoryDate,
          last_edited_by_user_id: userId,
        });
        await recordMemoryEdit(ctx, userId, updated);
        return { memory_id: updated.id, revision: updated.revision, updated_at: updated.updated_at };
      },
    );
    return [stored];
  },
});

/**
 * Sets or clears where a memory happened. Either partner can change it. It moves `updated_at` so
 * the change syncs, but not `revision`, so a place change never conflicts with a title or date
 * edit. The last write wins.
 */
export const set_memory_place = mutation({
  args: {
    p_memory_id: v.string(),
    p_place: placeArg,
    p_only_if_absent: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const memoryId = uuidArg(args.p_memory_id);
    const protection = { ...(await memoryProtection(ctx, userId)), revision: uuidArg(args.p_client_operation_id) };
    const place = await protectedPlace(ctx, args.p_place, {
      encrypted: protection.encrypted, owner: "memory", userId, coupleId: protection.coupleId, kind: "memory_place",
      object: memoryId, revision: protection.revision,
    });
    if (args.p_only_if_absent !== undefined && (!protection.encrypted || !place)) {
      fail("22023", "a protected place is required to fill a missing place");
    }

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "set_memory_place",
        scope: "memories",
        request: ["set_memory_place", memoryId, place, ...(args.p_only_if_absent ? [true] : [])],
      }),
      async () => {
        const memory = await requireWritableMemory(ctx, userId, memoryId);
        await assertMemoryMemberAllowed(ctx, memory.couple_id, memory.created_by_user_id, userId);
        // Another phone may have set one since the join, including an older client before import.
        if (args.p_only_if_absent && (memory.place !== undefined || memory.sealed_place !== undefined)) {
          return { memory_id: memory.id, revision: memory.revision, updated_at: memory.updated_at };
        }
        await consumeRateLimit(ctx, "contentEdit", userId);
        // Patching a field to undefined removes it.
        await ctx.db.patch(memory._id, withUpdatedAt({ ...NO_PLACE, ...place, last_edited_by_user_id: userId }));
        const updated = (await ctx.db.get(memory._id))!;
        await recordMemoryEdit(ctx, userId, updated);
        return { memory_id: updated.id, revision: updated.revision, updated_at: updated.updated_at };
      },
    );
    return [stored];
  },
});

export const hide_memory = mutation({
  args: {
    p_memory_id: v.string(),
    p_expected_revision: v.number(),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (!(args.p_expected_revision >= 1)) fail("23514", "expected memory revision is required");
    const memoryId = uuidArg(args.p_memory_id);

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "hide_memory",
        scope: "memories",
        request: ["hide_memory", memoryId, args.p_expected_revision],
      }),
      async () => {
        const memory = await requireWritableMemory(ctx, userId, memoryId);
        if (memory.revision !== args.p_expected_revision) fail("40001", "memory revision conflict");
        const hidden = await patchMemory(ctx, memory, { deleted_at: nowIso(), last_edited_by_user_id: userId });
        await deleteReactionsOf(ctx, "memory", memory.id);
        await deleteThreadOfSubject(ctx, memory.couple_id, { kind: "memory", id: memory.id });
        // Postgres ran this as a deferred trigger, after every write above.
        await queueMemoryMediaAssetsIfOrphaned(ctx, memory.id);
        return { memory_id: hidden.id, revision: hidden.revision, updated_at: hidden.updated_at };
      },
    );
    return [stored];
  },
});

export const upsert_memory_note = mutation({
  args: {
    p_memory_id: v.string(),
    p_expected_revision: v.optional(v.union(v.null(), v.number())),
    p_body: v.string(),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const memoryId = uuidArg(args.p_memory_id);
    const protection = { ...(await memoryProtection(ctx, userId)), revision: uuidArg(args.p_client_operation_id) };
    const body = await memoryNoteBody(ctx, protection, args.p_body, memoryId);
    const bodyRevision = protection.encrypted ? protection.revision.toLowerCase() : undefined;
    const expected = args.p_expected_revision ?? null;

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "upsert_memory_note",
        scope: "memories",
        request: ["upsert_memory_note", memoryId, expected === null ? "" : expected, body],
      }),
      async () => {
        const memory = await requireWritableMemory(ctx, userId, memoryId);
        await consumeRateLimit(ctx, "contentEdit", userId);
        const note = await ctx.db
          .query("memory_notes")
          .withIndex("by_memory_id_user_id", (q) => q.eq("memory_id", memory.id).eq("user_id", userId))
          .unique();
        let result: Doc<"memory_notes">;
        if (note) {
          if (note.deleted_at !== undefined || note.moderation_status !== "visible") {
            fail("42501", "memory note is not editable");
          }
          if (expected === null || note.revision !== expected) fail("40001", "memory note revision conflict");
          await ctx.db.patch(note._id, withTouch(note, { body, body_revision: bodyRevision }));
          result = (await ctx.db.get(note._id))!;
        } else {
          if (expected !== null && expected !== 0) fail("40001", "memory note revision conflict");
          result = await insertMemoryNote(ctx, { memory_id: memory.id, user_id: userId, body, body_revision: bodyRevision });
        }
        await ctx.db.patch(memory._id, withUpdatedAt({}));
        await recordMemoryEdit(ctx, userId, memory);
        return { note_id: result.id, revision: result.revision, updated_at: result.updated_at };
      },
    );
    return [stored];
  },
});

/**
 * Deletes the caller's own note on a memory while its revision is still `p_expected_revision`.
 * The memory and the partner's note stay. A note that is gone already, or that a moderator hid,
 * stays as it is. The row goes, so the person can write a new note there later.
 */
export const delete_memory_note = mutation({
  args: {
    p_memory_id: v.string(),
    p_expected_revision: v.number(),
    ...clientOperationArgs,
  },
  handler: async (ctx, args): Promise<null> => {
    const userId = await requireUserId(ctx);
    const memoryId = uuidArg(args.p_memory_id);

    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "delete_memory_note",
        scope: "memories",
        request: ["delete_memory_note", memoryId, args.p_expected_revision],
      }),
      async () => {
        const memory = await requireWritableMemory(ctx, userId, memoryId);
        const note = await ctx.db
          .query("memory_notes")
          .withIndex("by_memory_id_user_id", (q) => q.eq("memory_id", memory.id).eq("user_id", userId))
          .unique();
        if (!note || note.deleted_at !== undefined || note.moderation_status !== "visible") return null;
        if (note.revision !== args.p_expected_revision) fail("40001", "memory note revision conflict");
        await consumeRateLimit(ctx, "contentEdit", userId);
        await tombstoneReportTargets(ctx, "memory_note", note.id);
        await ctx.db.delete(note._id);
        await ctx.db.patch(memory._id, withUpdatedAt({}));
        await recordMemoryEdit(ctx, userId, memory);
        return null;
      },
    );
    return null;
  },
});

export const attach_memory_media = mutation({
  args: {
    p_memory_id: v.string(),
    p_media_asset_ids: nullableUuidArray,
    p_motion_asset_ids: v.optional(v.array(v.string())),
    p_call_id: v.optional(v.union(v.null(), v.string())),
    ...clientOperationArgs,
  },
  handler: async (ctx, args): Promise<string[]> => {
    const userId = await requireUserId(ctx);
    const mediaIds = (args.p_media_asset_ids ?? []).map(uuidArg);
    const motionIds = (args.p_motion_asset_ids ?? []).map(uuidArg);
    if (mediaIds.length === 0) fail("23514", "memory media asset ids are required");
    const memoryId = uuidArg(args.p_memory_id);
    const callId = optionalUuidArg(args.p_call_id);

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "attach_memory_media",
        scope: "memories",
        request: ["attach_memory_media", memoryId, mediaIds, motionIds, ...(callId === undefined ? [] : [callId])],
      }),
      async () => {
        await consumeRateLimit(ctx, "contentEdit", userId);
        const memory = await requireWritableMemory(ctx, userId, memoryId);
        if (callId !== undefined) await assertCallBelongsToCouple(ctx, memory.couple_id, callId);
        const memoryMediaIds = await attachMemoryMediaAssets(ctx, userId, memoryId, mediaIds, motionIds, callId, memory);
        await recordMemoryEdit(ctx, userId, memory);
        return { memory_media_ids: memoryMediaIds };
      },
    );
    return stored.memory_media_ids;
  },
});

export const remove_memory_media = mutation({
  args: {
    p_memory_media_id: v.string(),
    ...clientOperationArgs,
  },
  handler: async (ctx, args): Promise<string> => {
    const userId = await requireUserId(ctx);
    const memoryMediaId = uuidArg(args.p_memory_media_id);

    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "remove_memory_media",
        scope: "memories",
        request: ["remove_memory_media", memoryMediaId],
      }),
      async () => {
        const link = await getByUuid(ctx, "memory_media", memoryMediaId);
        if (
          !link ||
          link.deleted_at !== undefined ||
          link.moderation_status !== "visible" ||
          link.owner_user_id !== userId
        ) {
          fail("42501", "memory media is not removable");
        }
        const memory = await requireWritableMemory(ctx, userId, link.memory_id);

        await consumeRateLimit(ctx, "contentEdit", userId);
        const now = nowIso();
        // The row goes, so taking photos off and adding them again never grows the memory.
        await tombstoneReportTargets(ctx, "memory_media", link.id);
        await ctx.db.delete(link._id);
        await ctx.db.patch(memory._id, withUpdatedAt({}));
        await recordMemoryEdit(ctx, userId, memory);
        for (const assetId of memoryMediaAssetIds(link)) {
          const asset = await getByUuid(ctx, "media_assets", assetId);
          if (asset && asset.owner_user_id === userId && asset.storage_delete_status !== "deleted") {
            await ctx.db.patch(
              asset._id,
              withUpdatedAt({
                storage_delete_status: asset.storage_delete_status === "none" ? ("pending" as const) : asset.storage_delete_status,
                deleted_at: asset.deleted_at ?? now,
              }),
            );
          }
        }
        return { memory_media_id: link.id };
      },
    );
    return stored.memory_media_id;
  },
});

export const get_memories = readerQuery("memories:get_memories", {
  args: {
    p_updated_after: v.optional(v.union(v.null(), v.string())),
    p_cursor_memory_id: v.optional(v.union(v.null(), v.string())),
    p_limit: v.optional(v.union(v.null(), v.number())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const limit = args.p_limit ?? 100;
    if (!Number.isInteger(limit) || limit < 1 || limit > 200) fail("23514", "memory read limit is out of range");
    const updatedAfter = optionalTimestampArg(args.p_updated_after);
    const cursorId = optionalUuidArg(args.p_cursor_memory_id) ?? "00000000-0000-0000-0000-000000000000";
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);

    // Pages by the memory's own (updated_at, id). A note or photo change moves the
    // memory's updated_at, so the cursor sees it.
    let memories: Doc<"memories">[];
    if (updatedAfter === undefined) {
      memories = await ctx.db
        .query("memories")
        .withIndex("by_couple_id_updated_at_id", (q) => q.eq("couple_id", coupleId))
        .take(limit);
    } else {
      memories = await ctx.db
        .query("memories")
        .withIndex("by_couple_id_updated_at_id", (q) =>
          q.eq("couple_id", coupleId).eq("updated_at", updatedAfter).gt("id", cursorId),
        )
        .take(limit);
      if (memories.length < limit) {
        const later = await ctx.db
          .query("memories")
          .withIndex("by_couple_id_updated_at_id", (q) => q.eq("couple_id", coupleId).gt("updated_at", updatedAfter))
          .take(limit - memories.length);
        memories = [...memories, ...later];
      }
    }
    const rows = [];
    let mediaRead = 0;
    let bytes = 0;
    for (const memory of memories) {
      const { row, readBytes } = await buildMemoryRow(ctx, userId, memory);
      rows.push(row);
      // Each photo costs a read, and its description and the notes cost bytes, so a page of
      // photo-heavy or wordy memories ends early. The app's cursor is the last row it got, so it
      // asks for the rest next.
      mediaRead += row.memory_media_states.length;
      bytes += readBytes;
      if (mediaRead >= MEDIA_PER_MEMORY_PAGE || bytes >= BYTES_PER_MEMORY_PAGE) break;
    }
    return rows;
  },
});

/** Single-memory read by UUID so post-write refresh and conflict checks do 1 lookup instead of scanning all memories. */
export const get_memory = readerQuery("memories:get_memory", {
  args: {
    p_memory_id: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const memory = await getByUuid(ctx, "memories", uuidArg(args.p_memory_id));
    if (!memory || memory.couple_id !== coupleId) return null;
    const { row } = await buildMemoryRow(ctx, userId, memory);
    return row;
  },
});

/** About how many photos one `get_memories` page reads before it stops. */
const MEDIA_PER_MEMORY_PAGE = 1000;
/**
 * About how many bytes of rows one `get_memories` page reads before it stops. A function reads at
 * most 16 MiB, and one memory's rows hold at most about 4.5 MiB (`MEDIA_DESCRIPTION_MAX_LENGTH`).
 */
const BYTES_PER_MEMORY_PAGE = 4 * 1024 * 1024;

/** The memory as `get_memories` returns it, and about how many bytes of rows it read for it. */
async function buildMemoryRow(ctx: ReaderCtx, userId: string, memory: Doc<"memories">) {
  const visibleMemory = memory.deleted_at === undefined && memory.moderation_status === "visible";
  const [notes, rawLinks, thread] = await Promise.all([
    ctx.db
      .query("memory_notes")
      .withIndex("by_memory_id_updated_at", (q) => q.eq("memory_id", memory.id))
      .collect(),
    liveMemoryMedia(ctx, memory.id),
    ctx.db
      .query("memory_threads")
      .withIndex("by_memory_id", (q) => q.eq("memory_id", memory.id))
      .unique(),
  ]);
  const ownNote = notes.find((note) => note.user_id === userId) ?? null;
  const partnerNote = notes.filter((note) => note.user_id !== userId).at(-1) ?? null;
  const shownNote = (note: Doc<"memory_notes"> | null) =>
    note && visibleMemory && note.deleted_at === undefined && note.moderation_status === "visible" ? note : null;
  const noteBody = (note: Doc<"memory_notes"> | null) => shownNote(note)?.body ?? null;
  const noteBodyRevision = (note: Doc<"memory_notes"> | null) => shownNote(note)?.body_revision ?? null;

  const links = rawLinks.sort((a, b) =>
    a.owner_user_id !== b.owner_user_id ? (a.owner_user_id < b.owner_user_id ? -1 : 1) : a.sort_order - b.sort_order);

  const assetIdsToFetch = new Set<string>();
  for (const link of links) {
    assetIdsToFetch.add(link.media_asset_id);
    if (link.motion_media_asset_id !== undefined) assetIdsToFetch.add(link.motion_media_asset_id);
  }
  const uniqueAssetIds = [...assetIdsToFetch];
  const [loadedAssets, call] = await Promise.all([
    Promise.all(uniqueAssetIds.map((id) => getByUuid(ctx, "media_assets", id))),
    visibleMemory ? callSummaryOfMemory(ctx, memory, links) : Promise.resolve(null),
  ]);
  const assetById = new Map<string, Doc<"media_assets"> | null>();
  for (let i = 0; i < uniqueAssetIds.length; i += 1) {
    assetById.set(uniqueAssetIds[i]!, loadedAssets[i] ?? null);
  }

  const memoryMediaIds: string[] = [];
  const mediaAssetIds: string[] = [];
  const states = [];
  let readBytes = JSON.stringify(memory).length + JSON.stringify(notes).length + JSON.stringify(links).length;
  for (const link of links) {
    const asset = assetById.get(link.media_asset_id) ?? null;
    if (!asset) continue;
    readBytes += JSON.stringify(asset).length;
    const updatedAt = link.updated_at > asset.updated_at ? link.updated_at : asset.updated_at;
    const visibleLink = visibleMemory && link.deleted_at === undefined && link.moderation_status === "visible";
    const usableStill =
      asset.reserved_parent_kind === "memory_media" && asset.reserved_parent_id === link.id && isUsableMediaAsset(asset);
    const motion = link.motion_media_asset_id !== undefined ? (assetById.get(link.motion_media_asset_id) ?? null) : null;
    // A clip shows only with its photo, so a moderator who hides the photo hides the clip too.
    const playableMotion =
      visibleLink &&
      usableStill &&
      motion !== null &&
      motion.reserved_parent_kind === "memory_media" &&
      motion.reserved_parent_id === link.id &&
      isUsableMediaAsset(motion)
        ? motion
        : null;
    if (visibleLink && usableStill) {
      memoryMediaIds.push(link.id);
      mediaAssetIds.push(link.media_asset_id);
    }
    states.push({
      memory_media_id: link.id,
      media_asset_id: link.media_asset_id,
      owner_user_id: link.owner_user_id,
      sort_order: link.sort_order,
      deleted_at: link.deleted_at ?? null,
      moderation_status: link.moderation_status,
      asset_deleted_at: asset.deleted_at ?? null,
      asset_moderation_status: asset.moderation_status,
      asset_storage_delete_status: asset.storage_delete_status,
      media_type: asset.media_type,
      mime_type: asset.mime_type ?? null,
      width: asset.width ?? null,
      height: asset.height ?? null,
      duration_ms: asset.duration_ms ?? null,
      motion_media_asset_id: playableMotion?.id ?? null,
      accessibility_text: visibleLink &&
        asset.deleted_at === undefined && asset.moderation_status === "visible" ? asset.accessibility_text ?? null : null,
      updated_at: updatedAt,
    });
  }
  readBytes += call?.readBytes ?? 0;

  const row = {
    memory_id: memory.id,
    couple_id: memory.couple_id,
    title: visibleMemory ? memory.title : null,
    // What an encrypted title was sealed for: this operation, and the memory id when it differs.
    ...(visibleMemory && memory.title_revision !== undefined && {
      title_revision: memory.title_revision, title_object: memory.title_object ?? null,
    }),
    memory_date: memory.memory_date,
    ...(visibleMemory ? placeView(memory) : { place: null }),
    visit_id: memory.visit_id ?? null,
    created_by_user_id: memory.created_by_user_id,
    last_edited_by_user_id: memory.last_edited_by_user_id,
    revision: memory.revision,
    moderation_status: memory.moderation_status,
    deleted_at: memory.deleted_at ?? null,
    created_at: memory.created_at,
    updated_at: memory.updated_at,
    sync_updated_at: memory.updated_at,
    own_note_id: ownNote?.id ?? null,
    own_note_body: noteBody(ownNote),
    ...(noteBodyRevision(ownNote) !== null && { own_note_body_revision: noteBodyRevision(ownNote) }),
    own_note_revision: ownNote?.revision ?? null,
    own_note_updated_at: ownNote?.updated_at ?? null,
    own_note_deleted_at: ownNote?.deleted_at ?? null,
    own_note_moderation_status: ownNote?.moderation_status ?? null,
    partner_note_id: partnerNote?.id ?? null,
    partner_note_user_id: partnerNote?.user_id ?? null,
    partner_note_body: noteBody(partnerNote),
    ...(noteBodyRevision(partnerNote) !== null && { partner_note_body_revision: noteBodyRevision(partnerNote) }),
    partner_note_revision: partnerNote?.revision ?? null,
    partner_note_updated_at: partnerNote?.updated_at ?? null,
    partner_note_deleted_at: partnerNote?.deleted_at ?? null,
    partner_note_moderation_status: partnerNote?.moderation_status ?? null,
    memory_media_ids: memoryMediaIds,
    media_asset_ids: mediaAssetIds,
    memory_media_states: states,
    thread_id: thread?.thread_id ?? null,
    call: call?.summary ?? null,
  };
  return { row, readBytes };
}

/**
 * What the calls behind a call memory left, for the line where a memory shows its note: how long
 * they lasted together, the games played in the order they were played, and the first daily
 * question answered. A call back joins its photos into the earlier call's memory, so the calls are
 * the memory's own and those its photos name. A call still running has no row yet, and its end
 * moves the memory's `updated_at` (`touchCallMemories`), so the phones read it again.
 */
async function callSummaryOfMemory(ctx: ReaderCtx, memory: Doc<"memories">, links: Doc<"memory_media">[]) {
  const callIds = new Set([memory.call_id, ...links.map((link) => link.call_id)]);
  callIds.delete(undefined);
  const calls: Doc<"thread_messages">[] = [];
  for (const callId of callIds) {
    const row = await getByUuid(ctx, "thread_messages", callId!);
    if (row?.call?.outcome === "completed" && row.couple_id === memory.couple_id && row.deleted_at === undefined) {
      calls.push(row);
    }
  }
  if (calls.length === 0) return null;
  calls.sort((a, b) => (a.created_at < b.created_at ? -1 : a.created_at > b.created_at ? 1 : 0));
  let readBytes = jsonbByteLength(calls);

  let dailyQuestion: { short_prompt_en: string; short_prompt_nb: string } | null = null;
  const reader = new QuestionContentReader(ctx);
  for (const call of calls) {
    if (call.call!.daily_question_instance_id === undefined) continue;
    const instance = await getByUuid(ctx, "daily_question_instances", call.call!.daily_question_instance_id);
    if (!instance || instance.couple_id !== memory.couple_id || instance.status === "shuffled") continue;
    if ((await visibleAnswersOf(ctx, instance.id)).length === 0) continue;
    const content = await reader.get(instance.question_version_id);
    if (!content) continue;
    readBytes += jsonbByteLength(instance);
    dailyQuestion = { short_prompt_en: content.en.short_prompt, short_prompt_nb: content.nb.short_prompt };
    break;
  }

  return {
    summary: {
      duration_seconds: calls.reduce((total, call) => total + (call.call!.duration_seconds ?? 0), 0),
      games: [...new Set(calls.flatMap((call) => call.call!.games ?? []))],
      daily_question: dailyQuestion,
    },
    readBytes,
  };
}
