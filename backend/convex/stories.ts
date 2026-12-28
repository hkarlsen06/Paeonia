import { readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation } from "./_generated/server";
import { mutation } from "./lib/functions";
import { findCurrentCouple, getCurrentEntitledCoupleId, getEntitledCoupleIdForUser } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { isSupersededClientOperation, runClientOperation } from "./lib/clientOperations";
import { getByUuid, withUpdatedAt, type ReaderCtx } from "./lib/db";
import { fail } from "./lib/errors";
import { requireSealed } from "./lib/encryption";
import { optionalTimestampArg, optionalUuidArg, uuidArg } from "./lib/ids";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { enqueueStoryPostedNotification } from "./lib/notifications";
import { consumeRateLimit } from "./lib/rateLimits";
import { deleteReactionsOf } from "./lib/reactions";
import { deleteThreadOfSubject } from "./lib/threadSubjects";
import { addMs, nowIso } from "./lib/time";
import { mediaReference, requireMediaProtection } from "./lib/mediaEncryption";
import { isUsableMediaAsset } from "./lib/mediaAssetState";

// A story is a photo or a short video with an optional short caption that one partner posts as an
// "I thought about you" check-in. The phone shows it in a ring on Home for 24 hours after
// `created_at`, then keeps it in the Stories archive. The server stores no expiry and runs no cron.

/** The app caps captions at 100 characters and at this many code points, which this counts. */
const MAX_CAPTION_CODE_POINTS = 200;
/** The app caps notes at 60 characters and at this many code points, which this counts. */
const MAX_NOTE_CODE_POINTS = 120;
/** A note shows for this long after it was set, then the cron deletes it. */
const NOTE_LIFETIME_MS = 24 * 3_600_000;
/** Expired notes one cron run deletes before it schedules the next. */
const EXPIRED_NOTES_PER_RUN = 100;

const looksSealed = (value: string | undefined) => value?.trimStart().startsWith("p1.") ?? false;

/** Text as a reader may get it: only text sealed for its revision. Anything else reads as null. */
function readableText(text: string | undefined, revision: string | undefined) {
  if (text === undefined) return null;
  return revision && text.startsWith("p1.") ? { text, revision } : null;
}

function noteRow(row: Doc<"couple_notes">) {
  const readable = readableText(row.text, row.text_revision);
  return {
    user_id: row.user_id, text: readable?.text ?? null, created_at: row.created_at,
    ...(readable?.revision && { text_revision: readable.revision }),
  };
}

async function coupleNote(ctx: ReaderCtx, coupleId: string, userId: string) {
  return await ctx.db
    .query("couple_notes")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
}

async function storyRow(ctx: ReaderCtx, row: Doc<"stories">) {
  const deleted = row.deleted_at !== undefined;
  const asset = deleted ? null : await getByUuid(ctx, "media_assets", row.media_asset_id);
  const caption = deleted ? null : readableText(row.caption, row.caption_revision);
  const usable = asset && isUsableMediaAsset(asset) && asset.owner_user_id === row.author_user_id &&
    asset.couple_id === row.couple_id && asset.reserved_parent_id === row.id && asset.upload_purpose === "story_photo";
  const description = usable ? asset.accessibility_text : undefined;
  return {
    id: row.id,
    author_user_id: row.author_user_id,
    media_asset_id: row.media_asset_id,
    caption: caption?.text ?? null,
    ...(caption?.revision && { caption_revision: caption.revision }),
    ...(usable && asset.encrypted_descriptor
      ? { encrypted_media: mediaReference(asset, asset.encrypted_descriptor) } : {}),
    media_type: asset?.media_type ?? null,
    mime_type: asset?.mime_type ?? null,
    width: asset?.width ?? null,
    height: asset?.height ?? null,
    duration_ms: asset?.duration_ms ?? null,
    accessibility_text: description && looksSealed(description) ? description : null,
    created_at: row.created_at,
    updated_at: row.updated_at,
    seen_at: row.seen_at ?? null,
    deleted_at: row.deleted_at ?? null,
  };
}

/** The story as stored now, or null when it is missing, deleted, or another couple's. */
async function currentStory(ctx: ReaderCtx, storyId: string, coupleId: string) {
  const row = await getByUuid(ctx, "stories", storyId);
  return row && row.couple_id === coupleId && row.deleted_at === undefined ? await storyRow(ctx, row) : null;
}

/** Stories one `get_stories` page holds. Each costs a read of its photo's row. */
const STORY_PAGE_SIZE = 100;

/**
 * The caller's couple's stories that changed after the cursor (`p_updated_after` and
 * `p_cursor_story_id`, the last story the app got), oldest change first, and each partner's note.
 * A deleted story comes once more with `deleted_at` set, so the phone drops it. The app keeps what
 * it got, subscribes again from the last story while a page has any, and works out the 24 hours on
 * Home from `created_at`. Fails with `42501` without an entitled couple.
 */
export const get_stories = readerQuery("stories:get_stories", {
  args: {
    p_updated_after: v.optional(v.union(v.null(), v.string())),
    p_cursor_story_id: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const updatedAfter = optionalTimestampArg(args.p_updated_after);
    const cursorId = optionalUuidArg(args.p_cursor_story_id) ?? "";
    let rows: Doc<"stories">[];
    if (updatedAfter === undefined) {
      rows = await ctx.db
        .query("stories")
        .withIndex("by_couple_id_updated_at_id", (q) => q.eq("couple_id", coupleId))
        .take(STORY_PAGE_SIZE);
    } else {
      rows = await ctx.db
        .query("stories")
        .withIndex("by_couple_id_updated_at_id", (q) =>
          q.eq("couple_id", coupleId).eq("updated_at", updatedAfter).gt("id", cursorId))
        .take(STORY_PAGE_SIZE);
      if (rows.length < STORY_PAGE_SIZE) {
        rows.push(...(await ctx.db
          .query("stories")
          .withIndex("by_couple_id_updated_at_id", (q) => q.eq("couple_id", coupleId).gt("updated_at", updatedAfter))
          .take(STORY_PAGE_SIZE - rows.length)));
      }
    }
    const notes = await ctx.db
      .query("couple_notes")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId))
      .collect();
    return {
      couple_id: coupleId,
      stories: await Promise.all(rows.map((row) => storyRow(ctx, row))),
      notes: notes.map(noteRow),
    };
  },
});

/**
 * Posts the story `p_story_id` with the finalized photo or video `p_media_asset_id`. The phone
 * picks the id, so a post and its retries are the same write. The caption is a sealed envelope,
 * and no caption means none. Queues a push to the partner that never holds the caption. Returns the
 * story as stored now, also on a replay, or null when its author deleted it since.
 */
export const post_story = mutation({
  args: {
    p_story_id: v.string(),
    p_media_asset_id: v.string(),
    p_caption: v.optional(v.union(v.null(), v.string())),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const storyId = uuidArg(args.p_story_id);
    const assetId = uuidArg(args.p_media_asset_id);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const caption = args.p_caption ?? undefined;
    const revision = uuidArg(args.p_client_operation_id);
    if (caption !== undefined) {
      await requireSealed(ctx, caption, {
        userId, coupleId, kind: "story_caption", object: storyId, revision, audience: "s",
        maxBytes: MAX_CAPTION_CODE_POINTS * 4,
      });
    }

    const input = toClientOperation(args, {
      kind: "post_story",
      scope: `story:${storyId}`,
      request: { kind: "post_story", couple_id: coupleId, id: storyId, media_asset_id: assetId, caption: caption ?? null },
    });
    await runClientOperation(ctx, userId, input, async () => {
      await consumeRateLimit(ctx, "storyPost", userId);
      await assertNoPendingAccountDeletion(ctx, userId);

      const existing = await getByUuid(ctx, "stories", storyId);
      if (existing) {
        if (existing.couple_id !== coupleId || existing.author_user_id !== userId) {
          return fail("42501", "story belongs to someone else");
        }
        return null;
      }

      const asset = await getByUuid(ctx, "media_assets", assetId);
      if (!asset || asset.owner_user_id !== userId || asset.couple_id !== coupleId) {
        return fail("42501", "story media is not available");
      }
      if (
        asset.upload_purpose !== "story_photo" ||
        !(asset.media_type === "image" || asset.media_type === "video") ||
        asset.reserved_parent_kind !== "story" ||
        asset.reserved_parent_id !== storyId ||
        !isUsableMediaAsset(asset)
      ) {
        return fail("23514", "story media is not usable");
      }
      await requireMediaProtection(ctx, userId, asset);
      // The reader checks both the signed duration and the decoded movie against the limit.

      const now = nowIso();
      const docId = await ctx.db.insert("stories", {
        id: storyId,
        couple_id: coupleId,
        author_user_id: userId,
        media_asset_id: assetId,
        caption,
        caption_revision: caption ? revision : undefined,
        created_at: now,
        updated_at: now,
      });
      await enqueueStoryPostedNotification(ctx, (await ctx.db.get(docId))!);
      return null;
    });
    // Read after the operation, so a replay returns today's row (with `seen_at`) and not the
    // answer the first call stored.
    return await currentStory(ctx, storyId, coupleId);
  },
});

/**
 * Deletes the story `p_story_id` and the replies to it. Only its author may, also without a
 * subscription. A missing or already deleted one is fine.
 */
export const delete_story = mutation({
  args: { p_story_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const storyId = uuidArg(args.p_story_id);
    const coupleId = (await getEntitledCoupleIdForUser(ctx, userId)) ?? (await findCurrentCouple(ctx, userId))?.id;
    if (!coupleId) return fail("42501", "active entitled couple access is required");

    const input = toClientOperation(args, {
      kind: "delete_story",
      scope: `story:${storyId}`,
      request: { kind: "delete_story", couple_id: coupleId, id: storyId },
    });
    await runClientOperation(ctx, userId, input, async () => {
      const existing = await getByUuid(ctx, "stories", storyId);
      if (!existing || existing.deleted_at !== undefined) return null;
      if (existing.couple_id !== coupleId || existing.author_user_id !== userId) {
        return fail("42501", "only the author can delete a story");
      }
      await ctx.db.patch(existing._id, withUpdatedAt({ deleted_at: nowIso() }));
      await deleteReactionsOf(ctx, "story", existing.id);
      await deleteThreadOfSubject(ctx, existing.couple_id, { kind: "story", id: existing.id });
      await queueOrphanedMediaAssetForDelete(ctx, existing.media_asset_id);
      return null;
    });
    return null;
  },
});

/**
 * Records that the partner opened the story `p_story_id`. Keeps the first time. The author
 * opening their own story, a missing story, and a deleted one change nothing.
 */
export const mark_story_seen = mutation({
  args: { p_story_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const storyId = uuidArg(args.p_story_id);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const story = await getByUuid(ctx, "stories", storyId);
    if (!story || story.deleted_at !== undefined) return null;
    if (story.couple_id !== coupleId) return fail("42501", "story belongs to another couple");
    if (story.author_user_id !== userId && story.seen_at === undefined) {
      await ctx.db.patch(story._id, withUpdatedAt({ seen_at: nowIso() }));
    }
    return null;
  },
});

/**
 * Sets the caller's note, or removes it when `p_text` is null. A new note replaces the
 * old one and starts its 24 hours again. A late retry that a newer write from the same phone
 * already replaced changes nothing. Returns the note as stored now, or null when there is none.
 */
export const set_note = mutation({
  args: { p_text: v.union(v.null(), v.string()), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const text = args.p_text;
    const revision = uuidArg(args.p_client_operation_id);
    if (text !== null) {
      await requireSealed(ctx, text, {
        userId, coupleId, kind: "note", object: userId, revision, audience: "s", maxBytes: MAX_NOTE_CODE_POINTS * 4,
      });
    }

    const input = toClientOperation(args, {
      kind: "set_note",
      scope: `couple:${coupleId}:note`,
      request: { kind: "set_note", couple_id: coupleId, text },
    });
    await runClientOperation(ctx, userId, input, async () => {
      await consumeRateLimit(ctx, "noteSet", userId);
      await assertNoPendingAccountDeletion(ctx, userId);
      if (await isSupersededClientOperation(ctx, userId, input)) return null;
      const existing = await coupleNote(ctx, coupleId, userId);
      if (text === null) {
        if (existing) await ctx.db.delete(existing._id);
      } else if (existing) {
        await ctx.db.patch(existing._id, { text, text_revision: revision, created_at: nowIso() });
      } else {
        await ctx.db.insert("couple_notes", { couple_id: coupleId, user_id: userId, text, text_revision: revision, created_at: nowIso() });
      }
      return null;
    });
    const current = await coupleNote(ctx, coupleId, userId);
    return current ? noteRow(current) : null;
  },
});

/**
 * Deletes notes whose 24 hours are over, so a note is gone once it leaves Home and not only
 * hidden. The live query then drops it from both phones. Runs from the delete-expired-notes
 * cron, `EXPIRED_NOTES_PER_RUN` at a time, and schedules itself again while more are due.
 * Stories are not touched: they stay in the Stories archive in Memories.
 */
export const delete_expired_notes = internalMutation({
  args: {},
  handler: async (ctx) => {
    const cutoff = addMs(nowIso(), -NOTE_LIFETIME_MS);
    const expired = await ctx.db
      .query("couple_notes")
      .withIndex("by_created_at", (q) => q.lte("created_at", cutoff))
      .take(EXPIRED_NOTES_PER_RUN);
    for (const note of expired) await ctx.db.delete(note._id);
    if (expired.length === EXPIRED_NOTES_PER_RUN) {
      await ctx.scheduler.runAfter(0, internal.stories.delete_expired_notes, {});
    }
    return { deleted: expired.length };
  },
});
