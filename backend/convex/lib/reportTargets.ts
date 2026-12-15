import { internal } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import { backgroundWorkpool } from "./backgroundWorkpool";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { canAccessCoupleContent, pairPartnerOf } from "./access";
import { fail } from "./errors";
import { newUuid } from "./ids";
import { addMs, nowIso } from "./time";
import { isUsableMediaAsset } from "./mediaAssetState";

const REPORTABLE_MEMBER_STATUSES = ["active", "left", "ended_notice_pending", "ended_notice_seen"];
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function isReportableCouple(couple: Doc<"couples">, now: string): boolean {
  return (
    couple.status === "active" ||
    (couple.status === "ended" && couple.delete_after !== undefined && couple.delete_after > now)
  );
}

/** Port of `internal.can_report_relationship_content`. */
export async function canReportRelationshipContent(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
): Promise<boolean> {
  const member = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
  if (!member || !REPORTABLE_MEMBER_STATUSES.includes(member.status)) return false;
  const couple = await getByUuid(ctx, "couples", coupleId);
  return couple !== null && isReportableCouple(couple, nowIso());
}

/**
 * Port of `internal.find_reportable_relationship_between`. The newest couple
 * both users belong to, active first, then ended couples still inside the
 * retention window. The reported person is read from the pair, so someone who
 * deleted their account can still be reported until the couple is cleaned up.
 */
export async function findReportableRelationshipBetween(
  ctx: ReaderCtx,
  reporterUserId: string,
  reportedUserId: string,
): Promise<{ couple_id: string; pair_id: string } | null> {
  const now = nowIso();
  const memberships = await ctx.db
    .query("couple_members")
    .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", reporterUserId))
    .collect();
  let best: Doc<"couples"> | null = null;
  for (const reporter of memberships) {
    if (!REPORTABLE_MEMBER_STATUSES.includes(reporter.status)) continue;
    const couple = await getByUuid(ctx, "couples", reporter.couple_id);
    if (!couple || !isReportableCouple(couple, now)) continue;
    const pair = await getByUuid(ctx, "relationship_pairs", couple.pair_id);
    if (pairPartnerOf(pair, reporterUserId) !== reportedUserId) continue;
    const better =
      !best ||
      (couple.status === "active" && best.status !== "active") ||
      ((couple.status === "active") === (best.status === "active") && couple.created_at > best.created_at);
    if (better) best = couple;
  }
  return best ? { couple_id: best.id, pair_id: best.pair_id } : null;
}

export type ResolvedReportTarget = {
  target_kind: string;
  reported_user_id: string;
  couple_id: string;
  pair_id: string;
  snapshot: Record<string, unknown>;
  /** The revision of the target's sealed content, which disclosed evidence must name. Null without one. */
  evidence_revision: string | null;
};

function stripNulls(value: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(value).filter(([, item]) => item !== null && item !== undefined));
}

/** The conditions `resolve_content_report_target` and the snapshot copy put on a media asset. */
function isReportableAsset(asset: Doc<"media_assets"> | null): asset is Doc<"media_assets"> {
  return (
    asset !== null &&
    isUsableMediaAsset(asset)
  );
}

async function pairIdOf(ctx: ReaderCtx, coupleId: string | undefined): Promise<string | null> {
  const couple = await getByUuid(ctx, "couples", coupleId);
  return couple?.pair_id ?? null;
}

async function reportableMediaIds(
  ctx: ReaderCtx,
  links: { media_asset_id: string; keep?: boolean }[],
): Promise<string[]> {
  const ids: string[] = [];
  for (const link of links) {
    if (link.keep === false) continue;
    if (isReportableAsset(await getByUuid(ctx, "media_assets", link.media_asset_id))) ids.push(link.media_asset_id);
  }
  return ids;
}

/**
 * Port of `internal.resolve_content_report_target`. Returns null when the target
 * is missing or not reportable by `reporterUserId`. Fails with 23514 for an
 * unsupported kind or a missing `thread_message_media` asset id.
 */
export async function resolveContentReportTarget(
  ctx: ReaderCtx,
  reporterUserId: string,
  targetKind: string,
  targetId: string,
  targetAuxId: string | undefined,
): Promise<ResolvedReportTarget | null> {
  switch (targetKind) {
    case "daily_answer": {
      const answer = await getByUuid(ctx, "daily_question_answers", targetId);
      if (!answer || answer.deleted_at !== undefined || answer.moderation_status !== "visible") return null;
      const instance = await getByUuid(ctx, "daily_question_instances", answer.instance_id);
      if (!instance) return null;
      const pairId = await pairIdOf(ctx, instance.couple_id);
      if (!pairId) return null;
      // Port of `internal.can_view_daily_answer`, evaluated for the reporter.
      if (!(await canAccessCoupleContent(ctx, reporterUserId, instance.couple_id))) return null;
      if (answer.user_id !== reporterUserId) {
        const own = await ctx.db
          .query("daily_question_answers")
          .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", answer.instance_id).eq("user_id", reporterUserId))
          .unique();
        if (!own || own.deleted_at !== undefined || own.moderation_status !== "visible") return null;
      }
      const text = await ctx.db
        .query("daily_answer_text")
        .withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id))
        .unique();
      const links = await ctx.db
        .query("daily_answer_media")
        .withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", answer.id))
        .collect();
      return {
        target_kind: targetKind,
        reported_user_id: answer.user_id,
        couple_id: instance.couple_id,
        pair_id: pairId,
        snapshot: stripNulls({
          target_kind: targetKind,
          daily_answer_id: answer.id,
          answer_user_id: answer.user_id,
          created_at: answer.created_at,
          moderation_status: answer.moderation_status,
          text_body: text?.body,
          answer_revision: answer.answer_revision,
          media_asset_ids: await reportableMediaIds(ctx, links),
        }),
        evidence_revision: answer.answer_revision ?? null,
      };
    }
    case "memory": {
      const memory = await getByUuid(ctx, "memories", targetId);
      if (!memory || memory.deleted_at !== undefined || memory.moderation_status !== "visible") return null;
      const pairId = await pairIdOf(ctx, memory.couple_id);
      if (!pairId) return null;
      const links = await ctx.db
        .query("memory_media")
        .withIndex("by_memory_id_sort_order", (q) => q.eq("memory_id", memory.id))
        .collect();
      return {
        target_kind: targetKind,
        reported_user_id:
          memory.last_edited_by_user_id !== reporterUserId ? memory.last_edited_by_user_id : memory.created_by_user_id,
        couple_id: memory.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          memory_id: memory.id,
          title: memory.title,
          memory_date: memory.memory_date,
          created_by_user_id: memory.created_by_user_id,
          last_edited_by_user_id: memory.last_edited_by_user_id,
          moderation_status: memory.moderation_status,
          media_asset_ids: await reportableMediaIds(
            ctx,
            links.flatMap((link) =>
              [link.media_asset_id, link.motion_media_asset_id].flatMap((assetId) =>
                assetId === undefined
                  ? []
                  : [{ media_asset_id: assetId, keep: link.deleted_at === undefined && link.moderation_status === "visible" }],
              ),
            ),
          ),
        },
        evidence_revision: null,
      };
    }
    case "memory_note": {
      const note = await getByUuid(ctx, "memory_notes", targetId);
      if (!note || note.deleted_at !== undefined || note.moderation_status !== "visible") return null;
      const memory = await getByUuid(ctx, "memories", note.memory_id);
      if (!memory || memory.deleted_at !== undefined || memory.moderation_status !== "visible") return null;
      const pairId = await pairIdOf(ctx, memory.couple_id);
      if (!pairId) return null;
      return {
        target_kind: targetKind,
        reported_user_id: note.user_id,
        couple_id: memory.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          memory_note_id: note.id,
          memory_id: note.memory_id,
          note_user_id: note.user_id,
          body: note.body,
          moderation_status: note.moderation_status,
        },
        evidence_revision: null,
      };
    }
    case "memory_media": {
      const link = await getByUuid(ctx, "memory_media", targetId);
      if (!link || link.deleted_at !== undefined || link.moderation_status !== "visible") return null;
      const memory = await getByUuid(ctx, "memories", link.memory_id);
      if (!memory || memory.deleted_at !== undefined || memory.moderation_status !== "visible") return null;
      const pairId = await pairIdOf(ctx, memory.couple_id);
      if (!pairId || !isReportableAsset(await getByUuid(ctx, "media_assets", link.media_asset_id))) return null;
      return {
        target_kind: targetKind,
        reported_user_id: link.owner_user_id,
        couple_id: memory.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          memory_media_id: link.id,
          memory_id: link.memory_id,
          media_asset_id: link.media_asset_id,
          ...(link.motion_media_asset_id === undefined ? {} : { motion_media_asset_id: link.motion_media_asset_id }),
          owner_user_id: link.owner_user_id,
          moderation_status: link.moderation_status,
        },
        evidence_revision: null,
      };
    }
    case "thread_message": {
      const message = await getByUuid(ctx, "thread_messages", targetId);
      if (!message || message.deleted_at !== undefined || message.moderation_status !== "visible") return null;
      // A call's row in the chat holds nothing anyone wrote.
      if (message.call !== undefined) return fail("23514", "calls cannot be reported");
      if (message.talk !== undefined) return fail("23514", "asks to talk cannot be reported");
      const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
      if (!thread || thread.deleted_at !== undefined || thread.moderation_status !== "visible") return null;
      const pairId = await pairIdOf(ctx, thread.couple_id);
      if (!pairId) return null;
      const links = await ctx.db
        .query("thread_message_media")
        .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", message.id))
        .collect();
      return {
        target_kind: targetKind,
        reported_user_id: message.sender_user_id,
        couple_id: thread.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          message_id: message.id,
          thread_id: message.thread_id,
          sender_user_id: message.sender_user_id,
          body: message.body ?? null,
          ...(message.body_revision === undefined ? {} : { body_revision: message.body_revision }),
          moderation_status: message.moderation_status,
          media_asset_ids: await reportableMediaIds(ctx, links),
        },
        evidence_revision: message.body_revision ?? null,
      };
    }
    case "thread_message_media": {
      if (targetAuxId === undefined) {
        return fail("23514", "thread message media reports require a media asset id");
      }
      const link = await ctx.db
        .query("thread_message_media")
        .withIndex("by_message_id_media_asset_id", (q) => q.eq("message_id", targetId).eq("media_asset_id", targetAuxId))
        .unique();
      if (!link) return null;
      const message = await getByUuid(ctx, "thread_messages", link.message_id);
      if (!message || message.deleted_at !== undefined || message.moderation_status !== "visible") return null;
      const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
      if (!thread || thread.deleted_at !== undefined || thread.moderation_status !== "visible") return null;
      const pairId = await pairIdOf(ctx, thread.couple_id);
      if (!pairId || !isReportableAsset(await getByUuid(ctx, "media_assets", link.media_asset_id))) return null;
      return {
        target_kind: targetKind,
        reported_user_id: message.sender_user_id,
        couple_id: thread.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          message_id: message.id,
          media_asset_id: link.media_asset_id,
          sender_user_id: message.sender_user_id,
        },
        evidence_revision: null,
      };
    }
    case "widget_drawing_revision": {
      const revision = await getByUuid(ctx, "widget_drawing_revisions", targetId);
      if (!revision || revision.deleted_at !== undefined || revision.moderation_status !== "visible") return null;
      const canvas = await getByUuid(ctx, "widget_canvases", revision.canvas_id);
      if (!canvas || canvas.deleted_at !== undefined) return null;
      const pairId = await pairIdOf(ctx, canvas.couple_id);
      if (!pairId || !isReportableAsset(await getByUuid(ctx, "media_assets", revision.payload_media_asset_id))) {
        return null;
      }
      return {
        target_kind: targetKind,
        reported_user_id: revision.author_user_id,
        couple_id: canvas.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          widget_drawing_revision_id: revision.id,
          canvas_id: revision.canvas_id,
          author_user_id: revision.author_user_id,
          payload_media_asset_id: revision.payload_media_asset_id,
          moderation_status: revision.moderation_status,
        },
        evidence_revision: null,
      };
    }
    case "letter": {
      // Only a letter the reporter received and opened, since that is the only one they have read.
      const letter = await getByUuid(ctx, "letters", targetId);
      if (!letter || letter.deleted_at !== undefined || letter.moderation_status !== "visible" ||
          letter.state !== "opened" || letter.recipient_user_id !== reporterUserId) return null;
      const pairId = await pairIdOf(ctx, letter.couple_id);
      if (!pairId) return null;
      return {
        target_kind: targetKind,
        reported_user_id: letter.author_user_id,
        couple_id: letter.couple_id,
        pair_id: pairId,
        snapshot: stripNulls({
          target_kind: targetKind,
          letter_id: letter.id,
          author_user_id: letter.author_user_id,
          template_key: letter.template_key,
          body: letter.body,
          content_revision: letter.content_revision,
          created_at: letter.created_at,
          moderation_status: letter.moderation_status,
          media_asset_ids: await reportableMediaIds(ctx, letter.media_asset_id ? [{ media_asset_id: letter.media_asset_id }] : []),
        }),
        evidence_revision: letter.content_revision ?? null,
      };
    }
    case "media_asset": {
      const asset = await getByUuid(ctx, "media_assets", targetId);
      if (!isReportableAsset(asset) || asset.couple_id === undefined) return null;
      const pairId = await pairIdOf(ctx, asset.couple_id);
      if (!pairId) return null;
      return {
        target_kind: targetKind,
        reported_user_id: asset.owner_user_id,
        couple_id: asset.couple_id,
        pair_id: pairId,
        snapshot: {
          target_kind: targetKind,
          media_asset_id: asset.id,
          owner_user_id: asset.owner_user_id,
          bucket: asset.bucket,
          storage_path: asset.storage_path,
          media_type: asset.media_type,
          upload_purpose: asset.upload_purpose,
          moderation_status: asset.moderation_status,
        },
        evidence_revision: null,
      };
    }
    case "profile":
    case "conduct": {
      const relationship = await findReportableRelationshipBetween(ctx, reporterUserId, targetId);
      if (!relationship) return null;
      const profile = await ctx.db
        .query("profiles")
        .withIndex("by_user_id", (q) => q.eq("user_id", targetId))
        .unique();
      if (targetKind === "profile" && (!profile || profile.deleted_at !== undefined || profile.moderation_status !== "visible")) {
        return null;
      }
      return {
        target_kind: targetKind,
        reported_user_id: targetId,
        couple_id: relationship.couple_id,
        pair_id: relationship.pair_id,
        snapshot: stripNulls({
          target_kind: targetKind,
          reported_user_id: targetId,
          profile_display_name: profile?.display_name,
          profile_photo_asset_id: profile?.profile_photo_asset_id,
          profile_moderation_status: profile?.moderation_status,
        }),
        evidence_revision: null,
      };
    }
    default:
      return fail("23514", "report target kind is not supported");
  }
}

const TARGET_INDEX = {
  daily_answer: ["by_daily_answer_id", "daily_answer_id"],
  memory: ["by_memory_id", "memory_id"],
  memory_note: ["by_memory_note_id", "memory_note_id"],
  memory_media: ["by_memory_media_id", "memory_media_id"],
  thread_message: ["by_message_id", "message_id"],
  widget_drawing_revision: ["by_widget_drawing_revision_id", "widget_drawing_revision_id"],
  media_asset: ["by_media_asset_id", "media_asset_id"],
  profile: ["by_profile_user_id", "profile_user_id"],
  conduct: ["by_conduct_user_id", "conduct_user_id"],
  letter: ["by_letter_id", "letter_id"],
} as const;

/**
 * The id of an unresolved report on this target with the same reason and note, or null.
 * The caller uses this shortcut only when no new evidence was submitted.
 */
export async function openReportOnTarget(
  ctx: ReaderCtx,
  reporterUserId: string,
  targetKind: string,
  targetId: string,
  targetAuxId: string | undefined,
  reason: string,
  note: string | undefined,
): Promise<string | null> {
  let rows: Doc<"content_report_targets">[];
  if (targetKind === "thread_message_media") {
    rows = await ctx.db
      .query("content_report_targets")
      .withIndex("by_message_media_message_id_message_media_asset_id", (q) =>
        q.eq("message_media_message_id", targetId).eq("message_media_asset_id", targetAuxId),
      )
      .collect();
  } else {
    const entry = TARGET_INDEX[targetKind as keyof typeof TARGET_INDEX];
    if (!entry) return null;
    const [index, field] = entry;
    rows = await ctx.db
      .query("content_report_targets")
      .withIndex(index as "by_memory_id", (q) => q.eq(field as "memory_id", targetId))
      .collect();
  }
  for (const row of rows) {
    if (row.target_kind !== targetKind) continue;
    const report = await getByUuid(ctx, "content_reports", row.report_id);
    if (report && report.reporter_user_id === reporterUserId && report.resolved_at === undefined &&
        report.reason === reason && report.note === note) return report.id;
  }
  return null;
}

export function snapshotMediaIds(snapshot: Record<string, unknown>): string[] {
  const candidates: unknown[] = [
    ...(Array.isArray(snapshot.media_asset_ids) ? snapshot.media_asset_ids : []),
    snapshot.media_asset_id,
    snapshot.motion_media_asset_id,
    snapshot.payload_media_asset_id,
    snapshot.profile_photo_asset_id,
  ];
  const ids = new Set<string>();
  for (const candidate of candidates) {
    if (typeof candidate === "string" && UUID_PATTERN.test(candidate)) ids.add(candidate.toLowerCase());
  }
  return [...ids].sort();
}

// What one report copies. A memory holds up to 10 files, so this keeps a few full videos and every
// photo, and a report of a memory full of videos cannot make the server copy gigabytes.
const SNAPSHOT_MAX_BYTES = 256 * 1024 * 1024;

/**
 * Port of `internal.enqueue_report_snapshot_assets`. Queues a copy of every finalized, visible media
 * asset of the reported person that the snapshot references, one `backgroundWorkpool` job per copy.
 * The reporter's own files are no evidence, and they are left out. A file that an earlier report
 * already copied shares that copy, and the copies stop at `SNAPSHOT_MAX_BYTES`.
 */
export async function enqueueReportSnapshotAssets(
  ctx: WriterCtx,
  reportId: string,
  reportedUserId: string,
  targetSnapshot: Record<string, unknown>,
): Promise<void> {
  let bytes = 0;
  for (const assetId of snapshotMediaIds(targetSnapshot)) {
    const asset = await getByUuid(ctx, "media_assets", assetId);
    if (
      !isReportableAsset(asset) ||
      asset.owner_user_id !== reportedUserId ||
      asset.encrypted_descriptor !== undefined ||
      asset.shared_encrypted_descriptor !== undefined ||
      asset.bucket === "report-snapshots" ||
      asset.upload_finalized_at === undefined ||
      asset.byte_size === undefined ||
      asset.sha256 === undefined
    ) {
      continue;
    }
    const id = newUuid();
    const extension = /\.[A-Za-z0-9]{1,16}$/.exec(asset.storage_path)?.[0].toLowerCase() ?? "";
    const now = nowIso();
    const copies = await ctx.db
      .query("report_snapshot_assets")
      .withIndex("by_source_media_asset_id", (q) => q.eq("source_media_asset_id", asset.id))
      .collect();
    const copy = copies.find((row) => row.provenance === undefined && row.copy_status === "copied" &&
      row.storage_id !== undefined && row.sha256 === asset.sha256);
    if (copy) {
      await ctx.db.insert("report_snapshot_assets", {
        id,
        report_id: reportId,
        source_media_asset_id: asset.id,
        source_bucket: copy.source_bucket,
        source_storage_path: copy.source_storage_path,
        bucket: "report-snapshots",
        storage_path: `${reportId}/${id}${extension}`,
        media_type: copy.media_type,
        byte_size: copy.byte_size,
        sha256: copy.sha256,
        copy_status: "copied",
        copy_completed_at: now,
        storage_delete_status: "none",
        storage_delete_attempts: 0,
        storage_id: copy.storage_id,
        created_at: now,
        updated_at: now,
      });
      continue;
    }
    if (bytes + asset.byte_size > SNAPSHOT_MAX_BYTES) continue;
    bytes += asset.byte_size;
    await ctx.db.insert("report_snapshot_assets", {
      id,
      report_id: reportId,
      source_media_asset_id: asset.id,
      source_bucket: asset.bucket as "profile-photos" | "couple-media" | "widget-drawings" | "game-drawings",
      source_storage_path: asset.storage_path,
      bucket: "report-snapshots",
      storage_path: `${reportId}/${id}${extension}`,
      media_type: asset.media_type,
      byte_size: asset.byte_size,
      sha256: asset.sha256,
      copy_status: "pending_copy",
      storage_delete_status: "none",
      storage_delete_attempts: 0,
      created_at: now,
      updated_at: now,
    });
    await enqueueSnapshotCopy(ctx, id);
  }
}

export async function enqueueSnapshotCopy(ctx: WriterCtx, id: string): Promise<void> {
  await backgroundWorkpool.enqueueAction(
    ctx,
    internal.moderation.copy_report_snapshot_asset,
    { p_snapshot_asset_id: id },
    { onComplete: internal.moderation.report_snapshot_copy_finished, context: { snapshot_asset_id: id } },
  );
}

/** Retention for snapshots after the first moderation action: 180 days. */
export function snapshotDeleteAfter(from: string = nowIso()): string {
  return addMs(from, 180 * 86_400_000);
}
