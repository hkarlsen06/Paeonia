import type { Doc, Id, TableNames } from "../_generated/dataModel";
import { coupleGameRows } from "./gameRegistry";
import { endCoupleGameActivities } from "./liveActivities";
import { getByUuid, withTouch, withUpdatedAt, type CoupleRows, type WriterCtx } from "./db";
import { tombstoneReportTargets, type TombstoneTargetKind } from "./reports";
import { createRelationshipSyncEvent } from "./syncEvents";
import { nowIso } from "./time";
import { mediaBucket, moderationStatus } from "./validators";

/**
 * How many rows one cleanup or purge mutation may change. A row costs up to about eight database
 * calls, and a mutation may make 4096. A couple with more rows takes several mutations, each
 * scheduled by the one before it (`relationshipJobs.ts`).
 */
export const ROWS_PER_CHUNK = 400;

/**
 * How many threads, memories and questions one cleanup mutation looks into. A look costs up to
 * eleven index reads even when everything in it is hidden already, so a couple with years of
 * content that an earlier chunk hid still fits the 4096 calls of a mutation.
 */
export const PARENTS_PER_CHUNK = 100;

/**
 * Rows a chunk may still change, and threads, memories and questions it may still look into.
 * Callers that run a whole couple in one go pass nothing, and a missing `parents` has no limit.
 */
export type ChunkBudget = { left: number; parents?: number };

const unlimited = (): ChunkBudget => ({ left: 1_000_000 });

const PURGE_SCOPE = { relationship_content: "purge", location: "purge", widget_cache: "purge", pending_uploads: "purge" };

type ModerationStatus = Doc<"memories">["moderation_status"];
type Hideable = { _id: Id<TableNames>; deleted_at?: string; moderation_status: ModerationStatus };

const MODERATION_STATUSES = moderationStatus.members.map((member) => member.value);
/** Every bucket but `report-snapshots`, whose files belong to a report and outlive the couple. */
const COUPLE_BUCKETS = mediaBucket.members.map((member) => member.value).filter((bucket) => bucket !== "report-snapshots");

function softDeleteFields(row: { deleted_at?: string; moderation_status: ModerationStatus }, now: string) {
  return {
    deleted_at: row.deleted_at ?? now,
    moderation_status: row.moderation_status === "visible" ? ("hidden" as const) : row.moderation_status,
  };
}

/** True when hiding the row would change it. A hidden row is skipped, so a repeated chunk does no extra writes. */
const needsHiding = (row: { deleted_at?: string; moderation_status: ModerationStatus }) =>
  row.deleted_at === undefined || row.moderation_status === "visible";

async function emitMemberEvents(
  ctx: WriterCtx,
  couple: Doc<"couples">,
  reason: "relationship_cleanup" | "relationship_hard_purge",
): Promise<number> {
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id))
    .collect();
  for (const member of members) {
    await createRelationshipSyncEvent(ctx, {
      user_id: member.user_id,
      couple_id: couple.id,
      initiated_by_user_id: null,
      event_kind: "content_purged",
      reason,
      relationship_status: "deleted",
      member_status: member.status,
      ended_at: couple.ended_at ?? null,
      delete_after: couple.delete_after ?? null,
      local_purge_scope: PURGE_SCOPE,
    });
  }
  return members.length;
}

/** One cleanup or purge mutation's work on one couple, and what it did so far. */
type Chunk = {
  ctx: WriterCtx;
  couple: Doc<"couples">;
  now: string;
  budget: ChunkBudget;
  queued: number;
  deleted: number;
  mediaDeleted: number;
};

/**
 * Deletes the rows `read(n)` returns while the budget lasts. `children` deletes what hangs off a
 * row first, with the same budget, and returns false when the budget ran out before all of it was
 * gone. The row then stays for the next chunk, which finds its remaining children. Every read
 * must find only rows that are still there, so the next call goes on where this one stopped.
 * True when no row was left.
 */
async function deleteRows<Row extends { _id: Id<TableNames> }>(
  chunk: Chunk,
  read: (n: number) => Promise<Row[]>,
  children?: (row: Row) => Promise<boolean>,
): Promise<boolean> {
  if (chunk.budget.left <= 0) return false;
  const n = chunk.budget.left;
  const rows = await read(n);
  for (const row of rows) {
    if (chunk.budget.left <= 0) return false;
    if (children && !(await children(row))) return false;
    if (chunk.budget.left <= 0) return false;
    await chunk.ctx.db.delete(row._id);
    chunk.deleted += 1;
    chunk.budget.left -= 1;
  }
  return rows.length < n;
}

/** Deletes the couple's rows in each table, at most the budget. True when none were left. */
async function deleteCoupleRows(chunk: Chunk, tables: CoupleRows[]): Promise<boolean> {
  for (const rows of tables) {
    if (!(await deleteRows(chunk, (n) => rows(chunk.ctx, chunk.couple.id).take(n)))) return false;
  }
  return true;
}

/** A `children` callback for a reportable row with nothing hanging off it: its reports lose their live reference. */
const tombstoned =
  (chunk: Chunk, kind: TombstoneTargetKind) =>
  async <Row extends { id: string }>(row: Row): Promise<boolean> => {
    await tombstoneReportTargets(chunk.ctx, kind, row.id);
    return true;
  };

/**
 * The couple's rows that have no soft delete and nothing hanging off them, which the cleanup and
 * the purge delete a page at a time: every game table, then the couple's other small tables.
 */
const COUPLE_TABLES = (): CoupleRows[] => [
  ...coupleGameRows(),
  (ctx, coupleId) => ctx.db.query("partner_check_choices").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("encryption_history_pages").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("encryption_epochs").withIndex("by_couple_current", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("couple_hearts").withIndex("by_couple_id_sender_user_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("member_status").withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("call_reports").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("countdowns").withIndex("by_couple_id_deleted_at", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("call_plans").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("together_days").withIndex("by_couple_id_end_date", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("anniversary_recaps").withIndex("by_couple_id_anniversary_date", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("couple_notes").withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("widget_photos").withIndex("by_couple_id_sender_user_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("latest_partner_locations").withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("visits").withIndex("by_couple_id_deleted_at_end_date", (q) => q.eq("couple_id", coupleId)),
  (ctx, coupleId) => ctx.db.query("together_list_items").withIndex("by_couple_id_deleted_at", (q) => q.eq("couple_id", coupleId)),
];

/**
 * Clears what the members' rows hold about the relationship: the birthdays and the nicknames for
 * each other, and ends their game Live Activities. A couple has two members and a few activities.
 */
async function clearMembers(chunk: Chunk): Promise<void> {
  const { ctx, couple } = chunk;
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id))
    .collect();
  for (const member of members) {
    if (member.birthday === undefined && member.partner_nickname === undefined && member.nickname_revision === undefined) {
      continue;
    }
    await ctx.db.patch(member._id, withUpdatedAt({
      birthday: undefined, partner_nickname: undefined, nickname_revision: undefined,
    }));
    chunk.budget.left -= 1;
  }
  const ended = await endCoupleGameActivities(ctx, couple.id);
  chunk.deleted += ended;
  chunk.budget.left -= ended;
}

/**
 * Hides the rows that still need it. `read(status, live, n)` returns up to `n` rows in one
 * moderation status: every visible row, and for any other status only the rows without
 * `deleted_at`. A hidden row is in neither range, so no read sees a row an earlier chunk finished.
 * True when no row was left.
 */
async function hideRows<Row extends Hideable>(
  chunk: Chunk,
  read: (status: ModerationStatus, live: boolean, n: number) => Promise<Row[]>,
  hide: (row: Row, fields: ReturnType<typeof softDeleteFields>) => Promise<void>,
): Promise<boolean> {
  for (const status of MODERATION_STATUSES) {
    if (chunk.budget.left <= 0) return false;
    const n = chunk.budget.left;
    const rows = await read(status, status !== "visible", n);
    for (const row of rows) {
      await hide(row, softDeleteFields(row, chunk.now));
      chunk.budget.left -= 1;
    }
    if (rows.length === n) return false;
  }
  return true;
}

/** Hides one row when it needs it. False when the budget ran out first. */
async function hideOne<Row extends Hideable>(chunk: Chunk, row: Row, hide: (fields: ReturnType<typeof softDeleteFields>) => Promise<void>) {
  if (!needsHiding(row)) return true;
  if (chunk.budget.left <= 0) return false;
  await hide(softDeleteFields(row, chunk.now));
  chunk.budget.left -= 1;
  return true;
}

/** Where a cleanup step stopped: done, or the `_creationTime` of the last parent row it finished. */
type StepResult = { done: true } | { done: false; after?: number };

/**
 * Looks into the couple's parent rows (threads, memories, questions) in creation order after
 * `after`. `visit` returns false when the budget ran out inside a row, which is then looked into
 * again by the next chunk.
 */
async function eachParent<Row extends { _creationTime: number }>(
  chunk: Chunk,
  after: number | undefined,
  rows: AsyncIterable<Row>,
  visit: (row: Row) => Promise<boolean>,
): Promise<StepResult> {
  let finished = after;
  for await (const row of rows) {
    if (chunk.budget.left <= 0 || (chunk.budget.parents ?? 1) <= 0) return { done: false, after: finished };
    if (chunk.budget.parents !== undefined) chunk.budget.parents -= 1;
    if (!(await visit(row))) return { done: false, after: finished };
    finished = row._creationTime;
  }
  return { done: true };
}

const asDone = (done: boolean): StepResult => (done ? { done: true } : { done: false });

/** The parts of the cleanup, in order. A couple's `cleanup_step` and `cleanup_after` say where it stopped. */
const CLEANUP_STEPS: ((chunk: Chunk, after: number | undefined) => Promise<StepResult>)[] = [
  // Daily answers. An answer is always on one of the couple's questions, so a partner who deleted
  // their account, and has no member row left, still has their answers hidden.
  (chunk, after) =>
    eachParent(
      chunk,
      after,
      chunk.ctx.db
        .query("daily_question_instances")
        .withIndex("by_couple_id", (q) => q.eq("couple_id", chunk.couple.id).gt("_creationTime", after ?? 0)),
      async (instance) => {
        const answers = await chunk.ctx.db
          .query("daily_question_answers")
          .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id))
          .collect();
        for (const answer of answers) {
          if (!(await hideOne(chunk, answer, (fields) => chunk.ctx.db.patch(answer._id, withUpdatedAt(fields))))) return false;
        }
        return true;
      },
    ),
  (chunk, after) =>
    eachParent(
      chunk,
      after,
      chunk.ctx.db
        .query("conversation_threads")
        .withIndex("by_couple_id", (q) => q.eq("couple_id", chunk.couple.id).gt("_creationTime", after ?? 0)),
      async (thread) =>
        (await hideOne(chunk, thread, (fields) => chunk.ctx.db.patch(thread._id, withUpdatedAt(fields)))) &&
        (await hideRows(
          chunk,
          (status, live, n) =>
            chunk.ctx.db
              .query("thread_messages")
              .withIndex("by_thread_id_moderation_status_deleted_at_created_at", (q) =>
                live
                  ? q.eq("thread_id", thread.id).eq("moderation_status", status).eq("deleted_at", undefined)
                  : q.eq("thread_id", thread.id).eq("moderation_status", status),
              )
              .take(n),
          (message, fields) => chunk.ctx.db.patch(message._id, withUpdatedAt(fields)),
        )),
    ),
  (chunk, after) =>
    eachParent(
      chunk,
      after,
      chunk.ctx.db.query("memories").withIndex("by_couple_id", (q) => q.eq("couple_id", chunk.couple.id).gt("_creationTime", after ?? 0)),
      async (memory) =>
        (await hideOne(chunk, memory, (fields) => chunk.ctx.db.patch(memory._id, withTouch(memory, fields)))) &&
        (await hideRows(
          chunk,
          (status, live, n) =>
            chunk.ctx.db
              .query("memory_notes")
              .withIndex("by_memory_id_moderation_status_deleted_at", (q) =>
                live
                  ? q.eq("memory_id", memory.id).eq("moderation_status", status).eq("deleted_at", undefined)
                  : q.eq("memory_id", memory.id).eq("moderation_status", status),
              )
              .take(n),
          (note, fields) => chunk.ctx.db.patch(note._id, withTouch(note, fields)),
        )) &&
        (await hideRows(
          chunk,
          (status, live, n) =>
            chunk.ctx.db
              .query("memory_media")
              .withIndex("by_memory_id_moderation_status_deleted_at", (q) =>
                live
                  ? q.eq("memory_id", memory.id).eq("moderation_status", status).eq("deleted_at", undefined)
                  : q.eq("memory_id", memory.id).eq("moderation_status", status),
              )
              .take(n),
          (item, fields) => chunk.ctx.db.patch(item._id, withUpdatedAt(fields)),
        )),
    ),
  async (chunk) => {
    const { ctx, couple } = chunk;
    if (chunk.budget.left <= 0) return { done: false };
    const n = chunk.budget.left;
    const stories = await ctx.db
      .query("stories")
      .withIndex("by_couple_id_deleted_at", (q) => q.eq("couple_id", couple.id).eq("deleted_at", undefined))
      .take(n);
    for (const story of stories) {
      await ctx.db.patch(story._id, { deleted_at: chunk.now });
      chunk.budget.left -= 1;
    }
    return asDone(stories.length < n);
  },
  async (chunk) => {
    const { ctx, couple } = chunk;
    const pair = await getByUuid(ctx, "relationship_pairs", couple.pair_id);
    for (const authorId of pair ? [pair.user_low_id, pair.user_high_id] : []) {
      if (chunk.budget.left <= 0) return { done: false };
      const n = chunk.budget.left;
      const letters = await ctx.db
        .query("letters")
        .withIndex("by_couple_id_author_user_id_deleted_at_created_at_id", (q) =>
          q.eq("couple_id", couple.id).eq("author_user_id", authorId).eq("deleted_at", undefined),
        )
        .take(n);
      for (const letter of letters) {
        await ctx.db.patch(letter._id, { deleted_at: chunk.now });
        chunk.budget.left -= 1;
      }
      if (letters.length === n) return { done: false };
    }
    return { done: true };
  },
  async (chunk) => {
    const { ctx, couple } = chunk;
    const canvases = await ctx.db
      .query("widget_canvases")
      .withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id))
      .collect();
    for (const canvas of canvases) {
      if (canvas.deleted_at === undefined) {
        if (chunk.budget.left <= 0) return { done: false };
        await ctx.db.patch(canvas._id, withUpdatedAt({ deleted_at: chunk.now }));
        chunk.budget.left -= 1;
      }
      const hidden = await hideRows(
        chunk,
        (status, live, n) =>
          ctx.db
            .query("widget_drawing_revisions")
            .withIndex("by_canvas_id_moderation_status_deleted_at", (q) =>
              live
                ? q.eq("canvas_id", canvas.id).eq("moderation_status", status).eq("deleted_at", undefined)
                : q.eq("canvas_id", canvas.id).eq("moderation_status", status),
            )
            .take(n),
        (revision, fields) => ctx.db.patch(revision._id, withUpdatedAt(fields)),
      );
      if (!hidden) return { done: false };
    }
    return { done: true };
  },
  async (chunk) => {
    if (!(await deleteCoupleRows(chunk, COUPLE_TABLES()))) return { done: false };
    await clearMembers(chunk);
    return { done: true };
  },
  // A favorite is private to one person, so it goes with the content it points at. A reaction says
  // nothing without the content it is on, so it goes with it.
  async (chunk) => asDone(await deleteCoupleFavoritesAndReactions(chunk)),
  // The files go last. The media cron marks a queued file `failed` while any row still shows it, and
  // game rows have no soft delete, so a file queued before they are gone could stay for ever.
  async (chunk) => {
    const { ctx, couple } = chunk;
    for (const bucket of COUPLE_BUCKETS) {
      // A file queued by an earlier chunk, or before the cleanup, is pending or retrying with
      // `deleted_at`, and is in none of these ranges.
      for (const [status, live] of [
        ["none", false],
        ["failed", false],
        ["pending", true],
        ["retrying", true],
      ] as const) {
        if (chunk.budget.left <= 0) return { done: false };
        const n = chunk.budget.left;
        const assets = await ctx.db
          .query("media_assets")
          .withIndex("by_couple_id_bucket_storage_delete_status_deleted_at", (q) =>
            live
              ? q.eq("couple_id", couple.id).eq("bucket", bucket).eq("storage_delete_status", status).eq("deleted_at", undefined)
              : q.eq("couple_id", couple.id).eq("bucket", bucket).eq("storage_delete_status", status),
          )
          .take(n);
        for (const asset of assets) {
          await ctx.db.patch(
            asset._id,
            withUpdatedAt({
              deleted_at: asset.deleted_at ?? chunk.now,
              storage_delete_status: status === "retrying" ? ("retrying" as const) : ("pending" as const),
              last_storage_delete_error: undefined,
            }),
          );
          chunk.queued += 1;
          chunk.budget.left -= 1;
        }
        if (assets.length === n) return { done: false };
      }
    }
    return { done: true };
  },
];

/** Deletes the couple's favorites and reactions, at most the budget. True when none were left. */
async function deleteCoupleFavoritesAndReactions(chunk: Chunk): Promise<boolean> {
  const { ctx, couple } = chunk;
  return (
    (await deleteRows(chunk, (n) => ctx.db.query("favorites").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n))) &&
    (await deleteRows(chunk, (n) =>
      ctx.db.query("reactions").withIndex("by_couple_id_target_kind", (q) => q.eq("couple_id", couple.id)).take(n),
    ))
  );
}

/**
 * Port of `internal.cleanup_expired_relationship_content` for one couple: hides
 * the content, queues the media for storage deletion, drops shared locations,
 * marks the couple deleted, and tells each member. Orphan queueing is skipped on purpose:
 * the media step queues every file of the couple.
 *
 * It changes at most `budget.left` rows. When the budget runs out it saves where it stopped on
 * the couple (`cleanup_step`, `cleanup_after`) and returns `done: false`, and the caller runs it
 * again. Each read finds only rows an earlier chunk did not finish, so no chunk reads the whole couple.
 */
export async function cleanupCoupleContent(
  ctx: WriterCtx,
  couple: Doc<"couples">,
  now: string,
  budget: ChunkBudget = unlimited(),
): Promise<{ done: boolean; queued_media_count: number; sync_event_count: number }> {
  const current = (await ctx.db.get(couple._id))!;
  const chunk: Chunk = { ctx, couple: current, now, budget, queued: 0, deleted: 0, mediaDeleted: 0 };
  // Marks the couple before the first row changes, so a restore can never reopen a half-hidden couple.
  if (current.cleanup_started_at === undefined) {
    await ctx.db.patch(current._id, { cleanup_started_at: now });
  }

  let step = current.cleanup_step ?? 0;
  let after = current.cleanup_after;
  for (; step < CLEANUP_STEPS.length; step += 1, after = undefined) {
    const result = await CLEANUP_STEPS[step](chunk, after);
    if (!result.done) {
      if (step !== current.cleanup_step || result.after !== current.cleanup_after) {
        await ctx.db.patch(current._id, { cleanup_step: step, cleanup_after: result.after });
      }
      return { done: false, queued_media_count: chunk.queued, sync_event_count: 0 };
    }
  }

  await ctx.db.patch(current._id, {
    cleanup_step: undefined,
    cleanup_after: undefined,
    ...(current.status === "ended" ? withUpdatedAt({ status: "deleted" as const }) : {}),
  });
  const events = await emitMemberEvents(ctx, current, "relationship_cleanup");
  return { done: true, queued_media_count: chunk.queued, sync_event_count: events };
}

/** True when every stored file of a deleted couple is gone, which is when the hard purge may start. */
export async function isPurgeable(ctx: WriterCtx, couple: Doc<"couples">): Promise<boolean> {
  for (const bucket of COUPLE_BUCKETS) {
    // `deleted` sorts before every other status, so this range is every file not deleted yet.
    const waiting = await ctx.db
      .query("media_assets")
      .withIndex("by_couple_id_bucket_storage_delete_status_deleted_at", (q) =>
        q.eq("couple_id", couple.id).eq("bucket", bucket).gt("storage_delete_status", "deleted"),
      )
      .first();
    if (waiting) return false;
  }
  return true;
}

/** The parts of the purge, in order. Every part deletes what it reads, so it needs no saved place. */
const PURGE_STEPS: ((chunk: Chunk) => Promise<boolean>)[] = [
  (chunk) => {
    const { ctx, couple } = chunk;
    return deleteRows(
      chunk,
      (n) => ctx.db.query("daily_question_instances").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n),
      (instance) =>
        deleteRows(
          chunk,
          (n) => ctx.db.query("daily_question_answers").withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id)).take(n),
          async (answer) =>
            (await deleteRows(chunk, (n) =>
              ctx.db.query("daily_answer_media").withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", answer.id)).take(n),
            )) &&
            (await deleteRows(chunk, (n) =>
              ctx.db.query("daily_answer_partner_choice").withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id)).take(n),
            )) &&
            (await deleteRows(chunk, (n) =>
              ctx.db.query("daily_answer_option_choice").withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id)).take(n),
            )) &&
            (await deleteRows(chunk, (n) =>
              ctx.db.query("daily_answer_text").withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id)).take(n),
            )) &&
            (await tombstoned(chunk, "daily_answer")(answer)),
        ),
    );
  },
  async (chunk) => {
    const { ctx, couple } = chunk;
    return (
      (await deleteRows(chunk, (n) =>
        ctx.db.query("daily_question_threads").withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", couple.id)).take(n),
      )) &&
      (await deleteRows(chunk, (n) =>
        ctx.db.query("daily_answer_seen_states").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n),
      )) &&
      (await deleteRows(chunk, (n) =>
        ctx.db.query("topic_question_skips").withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", couple.id)).take(n),
      )) &&
      (await deleteRows(chunk, (n) => ctx.db.query("game_threads").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n)))
    );
  },
  (chunk) => {
    const { ctx, couple } = chunk;
    return deleteRows(
      chunk,
      (n) => ctx.db.query("conversation_threads").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n),
      async (thread) =>
        (await deleteRows(
          chunk,
          (n) => ctx.db.query("thread_messages").withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", thread.id)).take(n),
          async (message) =>
            (await deleteRows(
              chunk,
              (n) => ctx.db.query("thread_message_media").withIndex("by_message_id_sort_order", (q) => q.eq("message_id", message.id)).take(n),
              async (item) => {
                await tombstoneReportTargets(ctx, "thread_message_media", { message_id: message.id, media_asset_id: item.media_asset_id });
                return true;
              },
            )) && (await tombstoned(chunk, "thread_message")(message)),
        )) &&
        (await deleteRows(chunk, (n) =>
          ctx.db.query("thread_read_states").withIndex("by_thread_id_user_id", (q) => q.eq("thread_id", thread.id)).take(n),
        )),
    );
  },
  (chunk) => {
    const { ctx, couple } = chunk;
    return deleteRows(
      chunk,
      (n) => ctx.db.query("memories").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n),
      async (memory) =>
        (await deleteRows(chunk, (n) => ctx.db.query("memory_threads").withIndex("by_memory_id", (q) => q.eq("memory_id", memory.id)).take(n))) &&
        (await deleteRows(
          chunk,
          (n) => ctx.db.query("memory_media").withIndex("by_memory_id_sort_order", (q) => q.eq("memory_id", memory.id)).take(n),
          tombstoned(chunk, "memory_media"),
        )) &&
        (await deleteRows(
          chunk,
          (n) => ctx.db.query("memory_notes").withIndex("by_memory_id_user_id", (q) => q.eq("memory_id", memory.id)).take(n),
          tombstoned(chunk, "memory_note"),
        )) &&
        (await tombstoned(chunk, "memory")(memory)),
    );
  },
  (chunk) => {
    const { ctx, couple } = chunk;
    return deleteRows(
      chunk,
      (n) => ctx.db.query("stories").withIndex("by_couple_id_created_at", (q) => q.eq("couple_id", couple.id)).take(n),
      (story) => deleteRows(chunk, (n) => ctx.db.query("story_threads").withIndex("by_story_id", (q) => q.eq("story_id", story.id)).take(n)),
    );
  },
  (chunk) =>
    deleteRows(
      chunk,
      (n) => chunk.ctx.db.query("letters").withIndex("by_couple_id_created_at", (q) => q.eq("couple_id", chunk.couple.id)).take(n),
      tombstoned(chunk, "letter"),
    ),
  (chunk) => {
    const { ctx, couple } = chunk;
    return deleteRows(
      chunk,
      (n) => ctx.db.query("widget_canvases").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n),
      (canvas) =>
        deleteRows(
          chunk,
          (n) => ctx.db.query("widget_drawing_revisions").withIndex("by_canvas_id_created_at_id", (q) => q.eq("canvas_id", canvas.id)).take(n),
          tombstoned(chunk, "widget_drawing_revision"),
        ),
    );
  },
  (chunk) => deleteCoupleFavoritesAndReactions(chunk),
  // Normally gone since cleanup. This covers a purge that runs without it.
  async (chunk) => {
    if (!(await deleteCoupleRows(chunk, COUPLE_TABLES()))) return false;
    await clearMembers(chunk);
    return true;
  },
  async (chunk) => {
    const { ctx, couple } = chunk;
    return (
      (await deleteRows(chunk, (n) =>
        ctx.db
          .query("couple_activity_events")
          .withIndex("by_couple_id_couple_day_id_activity_kind", (q) => q.eq("couple_id", couple.id))
          .take(n),
      )) &&
      (await deleteRows(chunk, (n) => ctx.db.query("streak_states").withIndex("by_couple_id", (q) => q.eq("couple_id", couple.id)).take(n))) &&
      (await deleteRows(chunk, (n) =>
        ctx.db
          .query("daily_question_shuffles")
          .withIndex("by_couple_id_question_id_exclude_until", (q) => q.eq("couple_id", couple.id))
          .take(n),
      )) &&
      (await deleteRows(chunk, (n) =>
        ctx.db.query("couple_days").withIndex("by_couple_id_starts_at", (q) => q.eq("couple_id", couple.id)).take(n),
      )) &&
      (await deleteRows(chunk, (n) =>
        ctx.db.query("location_sharing_preferences").withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id)).take(n),
      ))
    );
  },
  async (chunk) => {
    // `isPurgeable` let the purge start, so every file but a report snapshot is deleted. A report
    // snapshot stays with its report.
    for (const bucket of COUPLE_BUCKETS) {
      const before = chunk.deleted;
      const gone = await deleteRows(
        chunk,
        (n) =>
          chunk.ctx.db
            .query("media_assets")
            .withIndex("by_couple_id_bucket_storage_delete_status_deleted_at", (q) =>
              q.eq("couple_id", chunk.couple.id).eq("bucket", bucket).eq("storage_delete_status", "deleted"),
            )
            .take(n),
        tombstoned(chunk, "media_asset"),
      );
      chunk.mediaDeleted += chunk.deleted - before;
      chunk.deleted = before;
      if (!gone) return false;
    }
    return true;
  },
];

/**
 * Port of `internal.purge_deleted_relationship_content` for one couple. Hard
 * deletes the couple's content. Each report target keeps its snapshot and loses
 * its live reference first.
 *
 * It changes at most `budget.left` rows. When the budget runs out it returns `done: false`
 * and the caller runs it again, and the rows deleted so far are gone from the next read.
 * The last chunk sets `purged_at` on the couple, which takes it out of the purge range.
 */
export async function purgeCoupleContent(
  ctx: WriterCtx,
  couple: Doc<"couples">,
  budget: ChunkBudget = unlimited(),
): Promise<{ done: boolean; media_rows_deleted: number; content_rows_deleted: number; sync_event_count: number }> {
  const chunk: Chunk = { ctx, couple, now: nowIso(), budget, queued: 0, deleted: 0, mediaDeleted: 0 };
  for (const step of PURGE_STEPS) {
    if (!(await step(chunk))) {
      return { done: false, media_rows_deleted: chunk.mediaDeleted, content_rows_deleted: chunk.deleted, sync_event_count: 0 };
    }
  }
  await ctx.db.patch(couple._id, withUpdatedAt({ purged_at: nowIso() }));
  const events = await emitMemberEvents(ctx, couple, "relationship_hard_purge");
  return { done: true, media_rows_deleted: chunk.mediaDeleted, content_rows_deleted: chunk.deleted, sync_event_count: events };
}
