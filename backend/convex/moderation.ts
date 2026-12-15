import { vOnCompleteArgs } from "@convex-dev/workpool";
import { v } from "convex/values";
import type { Doc, Id, TableNames } from "./_generated/dataModel";
import { internal } from "./_generated/api";
import { internalAction, internalMutation, internalQuery } from "./_generated/server";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { getByUuid, withTouch, withUpdatedAt } from "./lib/db";
import { fail } from "./lib/errors";
import { newUuid, optionalTimestampArg, uuidArg } from "./lib/ids";
import { storageSha256Hex } from "./lib/mediaAssets";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { memoryMediaAssetIds, touchMemoryForSync } from "./memories";
import { addPairSafetyWarningFlag, upsertRelationshipBlock } from "./lib/relationshipBlock";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { enqueueSnapshotCopy, snapshotDeleteAfter, snapshotMediaIds } from "./lib/reportTargets";
import { addMs, nowIso } from "./lib/time";
import { refreshThreadSummary, touchQuestionThread } from "./lib/threadSummary";

// ---- Operator moderation (run with `npx convex run moderation:<name>`) ----

const ACTIONS = [
  "hide",
  "remove",
  "restore",
  "reject_upload",
  "delete_storage",
  "create_pair_warning",
  "clear_pair_warning",
  "block_pair",
  "unblock_pair",
  // The operator read the report and nothing needs doing. It changes no content.
  "dismiss",
] as const;
type ActionKind = (typeof ACTIONS)[number];
type ModerationStatus = Doc<"profiles">["moderation_status"];

/** Port of `internal.infer_report_target_for_moderation`. Null when the report has no target row. */
export async function inferReportTarget(
  ctx: ReaderCtx,
  reportId: string,
): Promise<{ target_kind: string; target_id: string | null; target_aux_id: string | null } | null> {
  const target = await ctx.db
    .query("content_report_targets")
    .withIndex("by_report_id", (q) => q.eq("report_id", reportId))
    .first();
  if (!target) return null;
  return {
    target_kind: target.target_kind,
    target_id:
      target.daily_answer_id ??
      target.memory_id ??
      target.memory_note_id ??
      target.memory_media_id ??
      target.message_id ??
      target.message_media_message_id ??
      target.widget_drawing_revision_id ??
      target.media_asset_id ??
      target.profile_user_id ??
      target.conduct_user_id ??
      target.letter_id ??
      null,
    target_aux_id: target.message_media_asset_id ?? null,
  };
}

export const infer_report_target_for_moderation = internalQuery({
  args: { p_report_id: v.string() },
  handler: async (ctx, args) => {
    const target = await inferReportTarget(ctx, uuidArg(args.p_report_id));
    return target ? [target] : [];
  },
});

/** What `apply_report_moderation_action` needs to know about one moderated row. */
type LoadedTarget = {
  previousStatus: ModerationStatus;
  moderationReportId: string | undefined;
  /** Assets that block a restore while queued for deletion. */
  restoreAssetIds: string[];
  restoreMessage: string;
  /** Assets queued for deletion by `remove` and `delete_storage`. */
  storageAssetIds: string[];
  setStatus: (status: ModerationStatus, reportId: string | undefined) => Promise<void>;
};

const CONTENT_RESTORE_MESSAGE = "cannot restore content with media queued for storage deletion";
const MEDIA_RESTORE_MESSAGE = "cannot restore media queued for storage deletion";

function notFound(): never {
  return fail("22023", "moderation target was not found");
}

async function loadTarget(
  ctx: WriterCtx,
  kind: string,
  targetId: string | null,
  auxId: string | null,
  action: ActionKind,
): Promise<LoadedTarget> {
  const moderationPatch = (status: ModerationStatus, reportId: string | undefined) => ({
    moderation_status: status,
    moderated_at: nowIso(),
    moderation_report_id: reportId,
  });
  // The tables differ in their update trigger: set_updated_at or touch_updated_at_and_revision.
  const simple = <T extends TableNames>(row: Doc<T> & { moderation_status: ModerationStatus; moderation_report_id?: string }) =>
    ({
      previousStatus: row.moderation_status,
      moderationReportId: row.moderation_report_id,
      setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
        await ctx.db.patch(row._id as Id<T>, withUpdatedAt(moderationPatch(status, reportId)) as never);
      },
    }) satisfies Partial<LoadedTarget>;
  const touched = <T extends TableNames>(
    row: Doc<T> & { moderation_status: ModerationStatus; moderation_report_id?: string; revision: number },
  ) =>
    ({
      previousStatus: row.moderation_status,
      moderationReportId: row.moderation_report_id,
      setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
        await ctx.db.patch(row._id as Id<T>, withTouch(row, moderationPatch(status, reportId)) as never);
      },
    }) satisfies Partial<LoadedTarget>;
  const assetIdsOf = async (table: "daily_answer_media" | "memory_media" | "thread_message_media", id: string) => {
    if (table === "daily_answer_media") {
      return (await ctx.db.query(table).withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", id)).collect()).map(
        (row) => row.media_asset_id,
      );
    }
    if (table === "memory_media") {
      return (await ctx.db.query(table).withIndex("by_memory_id_sort_order", (q) => q.eq("memory_id", id)).collect()).flatMap(
        (row) => memoryMediaAssetIds(row),
      );
    }
    return (await ctx.db.query(table).withIndex("by_message_id_sort_order", (q) => q.eq("message_id", id)).collect()).map(
      (row) => row.media_asset_id,
    );
  };

  switch (kind) {
    case "daily_answer": {
      const row = await getByUuid(ctx, "daily_question_answers", targetId);
      if (!row) return notFound();
      const assets = await assetIdsOf("daily_answer_media", row.id);
      const base = simple(row);
      return {
        ...base,
        // Hiding an answer can close the question's chat, and showing it again can open it.
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          const instance = await getByUuid(ctx, "daily_question_instances", row.instance_id);
          if (instance) await touchQuestionThread(ctx, instance.couple_id, instance.question_id);
        },
        restoreAssetIds: assets,
        restoreMessage: CONTENT_RESTORE_MESSAGE,
        storageAssetIds: assets,
      };
    }
    case "memory": {
      const row = await getByUuid(ctx, "memories", targetId);
      if (!row) return notFound();
      const assets = await assetIdsOf("memory_media", row.id);
      const base = touched(row);
      return {
        ...base,
        // Hiding a memory takes its chat off the list, and showing it again puts the chat back.
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          const link = await ctx.db.query("memory_threads").withIndex("by_memory_id", (q) => q.eq("memory_id", row.id)).unique();
          if (link) await refreshThreadSummary(ctx, link.thread_id);
        },
        restoreAssetIds: assets,
        restoreMessage: CONTENT_RESTORE_MESSAGE,
        storageAssetIds: assets,
      };
    }
    case "memory_note": {
      const row = await getByUuid(ctx, "memory_notes", targetId);
      if (!row) return notFound();
      const base = touched(row);
      return {
        ...base,
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          await touchMemoryForSync(ctx, row.memory_id);
        },
        restoreAssetIds: [],
        restoreMessage: CONTENT_RESTORE_MESSAGE,
        storageAssetIds: [],
      };
    }
    case "memory_media": {
      const row = await getByUuid(ctx, "memory_media", targetId);
      if (!row || !(await getByUuid(ctx, "media_assets", row.media_asset_id))) return notFound();
      const base = simple(row);
      return {
        ...base,
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          await touchMemoryForSync(ctx, row.memory_id);
        },
        restoreAssetIds: memoryMediaAssetIds(row),
        restoreMessage: MEDIA_RESTORE_MESSAGE,
        storageAssetIds: memoryMediaAssetIds(row),
      };
    }
    case "thread_message": {
      const row = await getByUuid(ctx, "thread_messages", targetId);
      if (!row) return notFound();
      const assets = await assetIdsOf("thread_message_media", row.id);
      const base = simple(row);
      return {
        ...base,
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          await refreshThreadSummary(ctx, row.thread_id);
        },
        restoreAssetIds: assets,
        restoreMessage: CONTENT_RESTORE_MESSAGE,
        storageAssetIds: assets,
      };
    }
    case "thread_message_media": {
      // The moderation state lives on the media asset itself.
      const row = await getByUuid(ctx, "media_assets", auxId);
      if (!row) return notFound();
      return { ...simple(row), restoreAssetIds: [row.id], restoreMessage: MEDIA_RESTORE_MESSAGE, storageAssetIds: [row.id] };
    }
    case "widget_drawing_revision": {
      const row = await getByUuid(ctx, "widget_drawing_revisions", targetId);
      if (!row || !(await getByUuid(ctx, "media_assets", row.payload_media_asset_id))) return notFound();
      return {
        ...simple(row),
        restoreAssetIds: [row.payload_media_asset_id],
        restoreMessage: MEDIA_RESTORE_MESSAGE,
        storageAssetIds: [row.payload_media_asset_id],
      };
    }
    case "media_asset": {
      const row = await getByUuid(ctx, "media_assets", targetId);
      if (!row) return notFound();
      const base = simple(row);
      return {
        ...base,
        // Memory and story sync follow the row's own updated_at, so a memory or story showing this
        // file must move too.
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          for (const link of await ctx.db
            .query("memory_media")
            .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", row.id))
            .collect()) {
            await touchMemoryForSync(ctx, link.memory_id);
          }
          for (const link of await ctx.db
            .query("memory_media")
            .withIndex("by_motion_media_asset_id", (q) => q.eq("motion_media_asset_id", row.id))
            .collect()) {
            await touchMemoryForSync(ctx, link.memory_id);
          }
          for (const story of await ctx.db
            .query("stories")
            .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", row.id))
            .collect()) {
            await ctx.db.patch(story._id, withUpdatedAt({}));
          }
        },
        restoreAssetIds: [row.id],
        restoreMessage: MEDIA_RESTORE_MESSAGE,
        storageAssetIds: [row.id],
      };
    }
    case "letter": {
      const row = await getByUuid(ctx, "letters", targetId);
      if (!row) return notFound();
      const assets = row.media_asset_id ? [row.media_asset_id] : [];
      return {
        previousStatus: row.moderation_status,
        moderationReportId: row.moderation_report_id,
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await ctx.db.patch(row._id, moderationPatch(status, reportId));
        },
        restoreAssetIds: assets,
        restoreMessage: CONTENT_RESTORE_MESSAGE,
        storageAssetIds: assets,
      };
    }
    case "profile": {
      const row = targetId
        ? await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", targetId)).unique()
        : null;
      if (!row) return notFound();
      const photo = row.profile_photo_asset_id ? [row.profile_photo_asset_id] : [];
      const base = touched(row);
      return {
        ...base,
        // Only an explicit delete_storage removes a profile photo. A removed profile can be restored,
        // so its status alone does not let go of the photo: the profile stops naming it.
        setStatus: async (status: ModerationStatus, reportId: string | undefined) => {
          await base.setStatus(status, reportId);
          if (action === "delete_storage" && photo.length > 0) await ctx.db.patch(row._id, { profile_photo_asset_id: undefined });
        },
        restoreAssetIds: photo,
        restoreMessage: CONTENT_RESTORE_MESSAGE,
        storageAssetIds: action === "delete_storage" ? photo : [],
      };
    }
    default:
      return fail("23514", "moderation action cannot change this target kind");
  }
}

/** Port of `internal.apply_report_moderation_action`. Returns the moderation action id. */
export const apply_report_moderation_action = internalMutation({
  args: {
    p_report_id: v.string(),
    p_action_kind: v.string(),
    p_operator_identifier: v.string(),
    p_reason: v.optional(v.union(v.null(), v.string())),
    p_notes: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const report = await getByUuid(ctx, "content_reports", uuidArg(args.p_report_id));
    if (!report) {
      return fail("22023", "content report was not found");
    }
    const target = await inferReportTarget(ctx, report.id);
    if (!target) {
      return fail("22023", "content report target was not found");
    }

    const action = args.p_action_kind.trim().toLowerCase();
    const operatorIdentifier = args.p_operator_identifier.trim() || undefined;
    if (!(ACTIONS as readonly string[]).includes(action)) {
      fail("23514", "moderation action is not supported");
    }
    if (operatorIdentifier === undefined) {
      fail("23514", "moderation operator identifier is required");
    }
    const actionKind = action as ActionKind;

    const newStatus: ModerationStatus | undefined = (
      {
        hide: "hidden",
        remove: "removed",
        delete_storage: "removed",
        restore: "visible",
        reject_upload: "rejected",
      } as Partial<Record<ActionKind, ModerationStatus>>
    )[actionKind];

    let previousStatus: ModerationStatus | undefined;
    let storageAction: "none" | "queued_delete" | undefined;

    if (newStatus !== undefined) {
      const loaded = await loadTarget(ctx, target.target_kind, target.target_id, target.target_aux_id, actionKind);
      previousStatus = loaded.previousStatus;
      const restore = actionKind === "restore";
      if (restore) {
        if (loaded.moderationReportId !== report.id) {
          fail("23514", "cannot restore content moderated by a different report");
        }
        for (const assetId of loaded.restoreAssetIds) {
          const asset = await getByUuid(ctx, "media_assets", assetId);
          if (asset && (asset.deleted_at !== undefined || asset.storage_delete_status !== "none")) {
            fail("23514", loaded.restoreMessage);
          }
        }
      }
      await loaded.setStatus(newStatus, restore ? undefined : report.id);

      storageAction = "none";
      if (actionKind === "remove" || actionKind === "delete_storage") {
        let queued = 0;
        for (const assetId of loaded.storageAssetIds) {
          const asset = await getByUuid(ctx, "media_assets", assetId);
          if (!asset) continue;
          await ctx.db.patch(
            asset._id,
            withUpdatedAt({
              deleted_at: asset.deleted_at ?? nowIso(),
              storage_delete_status: asset.storage_delete_status === "deleted" ? ("deleted" as const) : ("pending" as const),
              last_storage_delete_error: undefined,
            }),
          );
          queued += 1;
        }
        if (queued > 0) {
          storageAction = "queued_delete";
        } else if (actionKind === "delete_storage") {
          fail("23514", "delete_storage found no storage assets for this target");
        }
      }
    } else if (actionKind === "create_pair_warning") {
      await addPairSafetyWarningFlag(ctx, report.pair_id, report.id);
    } else if (actionKind === "clear_pair_warning") {
      const flags = await ctx.db
        .query("pair_safety_warning_flags")
        .withIndex("by_pair_id_source_report_id", (q) => q.eq("pair_id", report.pair_id).eq("source_report_id", report.id))
        .collect();
      for (const flag of flags) await ctx.db.delete(flag._id);
    } else if (actionKind === "block_pair") {
      await upsertRelationshipBlock(ctx, report.pair_id, report.reporter_user_id, report.reported_user_id, report.id);
      await endRelationshipForPair(ctx, report.pair_id, report.reporter_user_id, "moderation_block");
    } else if (actionKind === "unblock_pair") {
      // The `moderation_actions` row below records the unblock. The block itself is gone.
      const blocks = await ctx.db
        .query("relationship_blocks")
        .withIndex("by_pair_id", (q) => q.eq("pair_id", report.pair_id))
        .collect();
      for (const block of blocks) await ctx.db.delete(block._id);
    }

    const now = nowIso();
    const actionId = newUuid();
    await ctx.db.insert("moderation_actions", {
      id: actionId,
      report_id: report.id,
      action_kind: actionKind,
      status: "applied",
      target_kind: target.target_kind,
      target_id: target.target_id ?? undefined,
      previous_moderation_status: previousStatus,
      new_moderation_status: newStatus,
      storage_action: storageAction,
      operator_kind: "operator",
      operator_identifier: operatorIdentifier,
      reason: args.p_reason ?? undefined,
      notes: args.p_notes ?? undefined,
      created_at: now,
      updated_at: now,
    });

    await ctx.db.patch(
      report._id,
      withUpdatedAt({
        status:
          actionKind === "restore"
            ? ("closed" as const)
            : actionKind === "dismiss"
              ? ("rejected" as const)
              : ("action_taken" as const),
        resolved_at: report.resolved_at ?? now,
      }),
    );

    // The first moderation action starts the snapshot retention clock.
    const deleteAfter = snapshotDeleteAfter(now);
    const snapshot = await ctx.db
      .query("report_snapshots")
      .withIndex("by_report_id", (q) => q.eq("report_id", report.id))
      .unique();
    if (snapshot && snapshot.delete_after === undefined) {
      await ctx.db.patch(snapshot._id, { delete_after: deleteAfter });
    }
    const snapshotAssets = await ctx.db
      .query("report_snapshot_assets")
      .withIndex("by_report_id_source_media_asset_id", (q) => q.eq("report_id", report.id))
      .collect();
    for (const asset of snapshotAssets) {
      if (asset.delete_after === undefined) {
        await ctx.db.patch(asset._id, withUpdatedAt({ delete_after: deleteAfter }));
      }
    }
    return actionId;
  },
});

// ---- Report snapshot asset pipeline ----

/** A pending legacy report keeps its source alive after removal of the original
 * post. It never grants access to a replacement upload or a protected file. */
async function snapshotCopySource(ctx: ReaderCtx, asset: Doc<"report_snapshot_assets"> | null) {
  if (!asset || asset.copy_status !== "pending_copy" || asset.provenance !== undefined ||
      asset.storage_delete_status !== "none" || asset.storage_deleted_at !== undefined ||
      asset.storage_id !== undefined || asset.copy_completed_at !== undefined ||
      !asset.source_media_asset_id || !asset.sha256 || !asset.byte_size ||
      (asset.delete_after !== undefined && asset.delete_after <= nowIso())) {
    return null;
  }
  const [source, report, snapshot] = await Promise.all([
    getByUuid(ctx, "media_assets", asset.source_media_asset_id),
    getByUuid(ctx, "content_reports", asset.report_id),
    ctx.db.query("report_snapshots").withIndex("by_report_id", q => q.eq("report_id", asset.report_id)).unique(),
  ]);
  const evidence = snapshot?.snapshot;
  if (!report || !snapshot || snapshot.delete_after !== asset.delete_after ||
      (report.resolved_at !== undefined && (!asset.delete_after || asset.delete_after > snapshotDeleteAfter(report.resolved_at))) ||
      !evidence?.target || evidence.reporter_evidence !== undefined ||
      evidence.report_id !== report.id || evidence.reporter_user_id !== report.reporter_user_id ||
      evidence.reported_user_id !== report.reported_user_id ||
      !snapshotMediaIds(evidence.target).includes(asset.source_media_asset_id)) return null;
  // Moderation may already have queued the source for deletion. A pending
  // report still holds it in mediaAssetHasLiveReference until this job ends.
  if (!source || source.owner_user_id !== report.reported_user_id ||
      source.storage_path !== asset.source_storage_path || source.bucket !== asset.source_bucket ||
      source.media_type !== asset.media_type || source.upload_status !== "finalized" || !source.upload_finalized_at ||
      source.encrypted_descriptor !== undefined || source.shared_encrypted_descriptor !== undefined ||
      source.storage_delete_status === "deleted" || source.storage_deleted_at !== undefined ||
      (source.deleted_at !== undefined && source.storage_delete_status === "none")) return null;
  const blob = source.storage_id ? await ctx.db.system.get(source.storage_id) : null;
  if (!blob) return { error: "source file is missing" };
  if (blob.size !== asset.byte_size || source.byte_size !== asset.byte_size) return { error: "source file size changed" };
  if (source.sha256 !== asset.sha256 || storageSha256Hex(blob.sha256) !== asset.sha256) {
    return { error: "source file checksum changed" };
  }
  return { source_storage_id: blob._id };
}

/** Portable exports omit workpool jobs. Follow the cursor even on pages with
 * nothing left to queue. The worker checks eligibility again at commit. */
export const requeue_snapshot_copies_after_restore = internalMutation({
  args: { cursor: v.optional(v.string()) },
  handler: async (ctx, args) => {
    const page = await ctx.db.query("report_snapshot_assets")
      .withIndex("by_copy_status", q => q.eq("copy_status", "pending_copy"))
      .paginate({ cursor: args.cursor ?? null, numItems: 24 });
    let queued = 0;
    for (const row of page.page) {
      const source = await snapshotCopySource(ctx, row);
      if (!source?.source_storage_id) continue;
      await enqueueSnapshotCopy(ctx, row.id);
      queued++;
    }
    return { queued, skipped: page.page.length - queued, cursor: page.isDone ? null : page.continueCursor };
  },
});

export const get_report_snapshot_copy_source = internalQuery({
  args: { p_snapshot_asset_id: v.string() },
  handler: async (ctx, args) => {
    const asset = await getByUuid(ctx, "report_snapshot_assets", uuidArg(args.p_snapshot_asset_id));
    return snapshotCopySource(ctx, asset);
  },
});

/** Port of `internal.mark_report_snapshot_asset_copied`, plus the stored blob id. */
export const mark_report_snapshot_asset_copied = internalMutation({
  args: { p_snapshot_asset_id: v.string(), p_storage_id: v.optional(v.id("_storage")) },
  handler: async (ctx, args) => {
    const asset = await getByUuid(ctx, "report_snapshot_assets", uuidArg(args.p_snapshot_asset_id));
    if (!asset || !args.p_storage_id) return false;
    const source = await snapshotCopySource(ctx, asset);
    if (!source?.source_storage_id || args.p_storage_id === source.source_storage_id) return false;
    const copy = await ctx.db.system.get(args.p_storage_id);
    if (!copy || copy.size !== asset.byte_size || storageSha256Hex(copy.sha256) !== asset.sha256) return false;
    await ctx.db.patch(asset._id, withUpdatedAt({
      copy_status: "copied" as const,
      copy_completed_at: nowIso(),
      last_copy_error: undefined,
      storage_id: args.p_storage_id,
    }));
    // A pending copy kept the source alive. The source may have lost its last other reference meanwhile.
    await queueOrphanedMediaAssetForDelete(ctx, asset.source_media_asset_id);
    return true;
  },
});

/**
 * The `backgroundWorkpool` job that `enqueueReportSnapshotAssets` queues for
 * each snapshot asset. Reads the source blob from Convex storage, checks its
 * size and checksum, and stores a second copy. A throw makes the pool try again.
 * A blob stored by a try whose row update then failed has no row, and
 * `sweep_orphan_storage` removes it.
 */
export const copy_report_snapshot_asset = internalAction({
  args: { p_snapshot_asset_id: v.string() },
  handler: async (ctx, args): Promise<boolean> => {
    const asset = await ctx.runQuery(internal.moderation.get_report_snapshot_copy_source, args);
    if (!asset) return false;
    if (!asset.source_storage_id) throw new Error(asset.error);
    const blob = await ctx.storage.get(asset.source_storage_id);
    if (!blob) throw new Error("source file is missing");
    const storageId = await ctx.storage.store(blob);
    const attached = await ctx.runMutation(internal.moderation.mark_report_snapshot_asset_copied, {
      p_snapshot_asset_id: args.p_snapshot_asset_id,
      p_storage_id: storageId,
    });
    // A duplicate restore job can lose the race after it has already copied the file.
    if (!attached && storageId !== asset.source_storage_id) await ctx.storage.delete(storageId);
    return attached;
  },
});

/**
 * The pool calls this when a copy job ends. A copy that failed every try, or whose job was
 * canceled, becomes `copy_failed`, because nothing else would pick it up again.
 */
export const report_snapshot_copy_finished = internalMutation({
  args: vOnCompleteArgs(v.object({ snapshot_asset_id: v.string() })),
  handler: async (ctx, { context, result }) => {
    if (result.kind === "success") return;
    const asset = await getByUuid(ctx, "report_snapshot_assets", context.snapshot_asset_id);
    if (!asset || asset.copy_status !== "pending_copy") return;
    await ctx.db.patch(
      asset._id,
      withUpdatedAt({
        copy_status: "copy_failed" as const,
        last_copy_error:
          result.kind === "failed"
            ? Array.from(result.error.trim()).slice(0, 4000).join("") || undefined
            : "copy was canceled",
      }),
    );
    await queueOrphanedMediaAssetForDelete(ctx, asset.source_media_asset_id);
  },
});

const STORAGE_DELETE_RETRY_MS = 15 * 60_000;
const STORAGE_DELETE_MAX_ATTEMPTS = 5;
/** A round of tries that ran out starts again this long after its last try. */
const STORAGE_DELETE_ROUND_GAP_MS = 6 * 3_600_000;

function checkClaimWindow(limit: number, maxAttempts: number): void {
  if (!Number.isInteger(limit) || limit < 1 || limit > 500) {
    fail("23514", "report snapshot storage delete limit is out of range");
  }
  if (!Number.isInteger(maxAttempts) || maxAttempts < 1 || maxAttempts > 25) {
    fail("23514", "report snapshot storage delete max attempts is out of range");
  }
}

/**
 * Collapses `claim_report_snapshot_storage_deletes`,
 * `mark_report_snapshot_storage_deleted` and `..._delete_failed`. Convex deletes
 * the blob inside the mutation, so claim, delete, and mark share one transaction.
 * A round has `maxAttempts` tries, `STORAGE_DELETE_RETRY_MS` apart. A `failed` row starts a
 * new round `STORAGE_DELETE_ROUND_GAP_MS` after its last try, so an expired snapshot is
 * never kept for good.
 */
export const delete_expired_report_snapshot_storage = internalMutation({
  args: { p_now: v.optional(v.string()), p_limit: v.optional(v.number()), p_max_attempts: v.optional(v.number()) },
  handler: async (ctx, args) => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    const limit = args.p_limit ?? 100;
    const maxAttempts = args.p_max_attempts ?? STORAGE_DELETE_MAX_ATTEMPTS;
    checkClaimWindow(limit, maxAttempts);
    const retryBefore = addMs(now, -STORAGE_DELETE_RETRY_MS);
    const newRoundBefore = addMs(now, -STORAGE_DELETE_ROUND_GAP_MS);

    // Only rows whose retention ended, oldest first, so the read stays one page however many
    // snapshots wait for their 180 days. A row that never copied has no blob, and the purge below
    // deletes it.
    const due: Doc<"report_snapshot_assets">[] = [];
    for (const status of ["none", "pending", "retrying", "failed"] as const) {
      const rows = await ctx.db
        .query("report_snapshot_assets")
        .withIndex("by_storage_delete_status_delete_after", (q) =>
          q.eq("storage_delete_status", status).gt("delete_after", undefined).lte("delete_after", now),
        )
        .take(limit);
      due.push(
        ...rows.filter(
          (row) =>
            row.copy_status === "copied" &&
            (status === "failed" || row.storage_delete_attempts < maxAttempts) &&
            (status !== "retrying" || row.updated_at <= retryBefore) &&
            (status !== "failed" || row.updated_at <= newRoundBefore),
        ),
      );
    }
    due.sort((a, b) =>
      a.delete_after! !== b.delete_after! ? (a.delete_after! < b.delete_after! ? -1 : 1) : a.id < b.id ? -1 : 1,
    );

    let deleted = 0;
    let failed = 0;
    for (const asset of due.slice(0, limit)) {
      const attempts = asset.storage_delete_status === "retrying" ? asset.storage_delete_attempts + 1 : 1;
      try {
        // A later report of the same file shares this copy, and keeps the blob while it waits.
        const sharedWith = asset.storage_id
          ? (
              await ctx.db
                .query("report_snapshot_assets")
                .withIndex("by_storage_id", (q) => q.eq("storage_id", asset.storage_id))
                .take(2)
            ).some((row) => row._id !== asset._id)
          : false;
        if (asset.storage_id && !sharedWith && (await ctx.db.system.get(asset.storage_id))) {
          await ctx.storage.delete(asset.storage_id);
        }
        await ctx.db.patch(
          asset._id,
          withUpdatedAt({
            storage_delete_status: "deleted" as const,
            storage_delete_attempts: attempts,
            storage_deleted_at: now,
            last_storage_delete_error: undefined,
            storage_id: undefined,
          }),
        );
        deleted += 1;
      } catch (error) {
        failed += 1;
        await ctx.db.patch(
          asset._id,
          withUpdatedAt({
            storage_delete_status: attempts >= maxAttempts ? ("failed" as const) : ("retrying" as const),
            storage_delete_attempts: attempts,
            last_storage_delete_error: (error instanceof Error ? error.message : String(error)).slice(0, 4000),
          }),
        );
      }
    }
    return { claimed: deleted + failed, deleted, failed };
  },
});

/**
 * Expire report content independently of blob cleanup. Retain only the asset rows needed to
 * delete a copied blob, so a storage outage cannot extend disclosure retention.
 */
export const purge_deleted_report_snapshots = internalMutation({
  args: { p_now: v.optional(v.string()), p_limit: v.optional(v.number()) },
  handler: async (ctx, args) => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    const limit = args.p_limit ?? 100;
    if (!Number.isInteger(limit) || limit < 1 || limit > 1000) {
      fail("23514", "report snapshot purge limit is out of range");
    }

    const due = (status: "none" | "deleted") =>
      ctx.db
        .query("report_snapshot_assets")
        .withIndex("by_storage_delete_status_delete_after", (q) =>
          q.eq("storage_delete_status", status).gt("delete_after", undefined).lte("delete_after", now),
        )
        .take(limit);
    // A copy in "none" that did copy waits for `delete_expired_report_snapshot_storage`, which moves
    // it out of the range, so the rows in front of a page clear.
    const purgeable = [
      ...(await due("deleted")),
      ...(await due("none")).filter((asset) => asset.copy_status !== "copied"),
    ].slice(0, limit);
    for (const asset of purgeable) await ctx.db.delete(asset._id);
    // A copy that never finished kept its source alive until now.
    for (const asset of purgeable) {
      if (asset.copy_status === "pending_copy") await queueOrphanedMediaAssetForDelete(ctx, asset.source_media_asset_id);
    }

    // The only copy of the chosen text, readable digests and file openings lives here. Keeping
    // expired snapshots for stuck uploads also blocks the next page of due snapshots.
    const snapshots = await ctx.db
      .query("report_snapshots")
      .withIndex("by_delete_after", (q) => q.gt("delete_after", undefined).lte("delete_after", now))
      .take(limit);
    for (const snapshot of snapshots) await ctx.db.delete(snapshot._id);
    return { snapshot_asset_rows_deleted: purgeable.length, snapshot_rows_deleted: snapshots.length };
  },
});

/** Cron entry point: delete expired snapshot blobs, then purge the finished rows. */
export const cleanup_report_snapshots = internalMutation({
  args: {},
  handler: async (ctx): Promise<{ storage: unknown; purged: unknown }> => {
    const storage: unknown = await ctx.runMutation(internal.moderation.delete_expired_report_snapshot_storage, {});
    const purged: unknown = await ctx.runMutation(internal.moderation.purge_deleted_report_snapshots, {});
    return { storage, purged };
  },
});
