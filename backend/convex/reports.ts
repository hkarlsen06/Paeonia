import { readerQuery } from "./lib/protectedReader";
import { v, type ObjectType } from "convex/values";
import { mutation } from "./lib/functions";
import { type MutationCtx, type QueryCtx } from "./_generated/server";
import { alertAdminsOfNewCase } from "./lib/adminAlerts";
import { requireUserId } from "./lib/auth";
import { runClientOperation } from "./lib/clientOperations";
import { encryptionRequired } from "./lib/encryption";
import { fail } from "./lib/errors";
import { newUuid, optionalTimestampArg, optionalUuidArg, uuidArg } from "./lib/ids";
import { consumeRateLimit } from "./lib/rateLimits";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { addPairSafetyWarningFlag, blockRelationship } from "./lib/relationshipBlock";
import {
  assertReportEvidence,
  contentFreeSnapshot,
  parseReportEvidence,
  reportEvidenceArg,
  reportEvidenceSource,
  requireDisclosableMedia,
  storeReportEvidence,
} from "./lib/reportEvidence";
import {
  canReportRelationshipContent,
  enqueueReportSnapshotAssets,
  openReportOnTarget,
  resolveContentReportTarget,
  type ResolvedReportTarget,
} from "./lib/reportTargets";
import { nowIso } from "./lib/time";

const REASONS = [
  "harassment",
  "abuse",
  "threat",
  "sexual_content",
  "hate",
  "privacy",
  "impersonation",
  "self_harm",
  "spam",
  "other",
] as const;
type Reason = (typeof REASONS)[number];

const reportArgs = {
  p_reason: v.string(),
  p_note: v.optional(v.union(v.null(), v.string())),
  p_target_kind: v.string(),
  p_target_id: v.string(),
  p_target_aux_id: v.optional(v.union(v.null(), v.string())),
  p_block_reported_user: v.optional(v.union(v.null(), v.boolean())),
  /** What the reporter chose to show the safety team, read on their phone (lib/reportEvidence.ts). */
  p_evidence: reportEvidenceArg,
  /** The consent text the reporter agreed to. Required with evidence. */
  p_disclosure_version: v.optional(v.union(v.null(), v.number())),
  p_client_operation_id: v.string(),
  p_client_id: v.string(),
  p_client_sequence: v.number(),
  p_local_created_at: v.string(),
};

type ReportArgs = ObjectType<typeof reportArgs>;

/** Port of `internal.submit_content_report`. Returns the report id. */
async function submitContentReport(ctx: MutationCtx, args: ReportArgs, leaveRelationship: boolean): Promise<string> {
  const userId = await requireUserId(ctx);
  const reason = args.p_reason.trim().toLowerCase();
  const targetKind = args.p_target_kind.trim().toLowerCase();
  const note = (args.p_note ?? "").trim() || undefined;
  if (!(REASONS as readonly string[]).includes(reason)) {
    fail("23514", "report reason is not supported");
  }
  if (note !== undefined && Array.from(note).length > 4000) {
    fail("23514", "report note is too long");
  }
  const targetId = uuidArg(args.p_target_id);
  const targetAuxId = optionalUuidArg(args.p_target_aux_id);
  const blockReportedUser = args.p_block_reported_user ?? false;
  const evidence = parseReportEvidence(args.p_evidence, targetKind, args.p_disclosure_version);
  const hasEvidence = evidence.files.length > 0 || evidence.texts.length > 0;
  const operationId = uuidArg(args.p_client_operation_id);

  const stored = await runClientOperation(
    ctx,
    userId,
    {
      client_operation_id: operationId,
      client_id: uuidArg(args.p_client_id),
      client_sequence: args.p_client_sequence,
      local_created_at: optionalTimestampArg(args.p_local_created_at)!,
      operation_kind: "submit_content_report",
      idempotency_scope: "reports",
      request: {
        kind: "submit_content_report",
        reason,
        note: note ?? "",
        target_kind: targetKind,
        target_id: targetId,
        target_aux_id: targetAuxId ?? "",
        leave_relationship: leaveRelationship,
        block_reported_user: blockReportedUser,
        // Check the actual evidence against its retained snapshot below. The receipt must not
        // outlive the snapshot with even a guessable fingerprint of a short disclosure.
        ...(hasEvidence ? { disclosure_version: args.p_disclosure_version } : {}),
      },
    },
    async () => {
      await consumeRateLimit(ctx, "contentReport", userId);
      const target = await requireReportableTarget(ctx, userId, targetKind, targetId, targetAuxId);

      // A new disclosure gets its own ticket and retention clock. Only a repeat that adds no
      // material can return an existing open report. Still honor an additional block or leave.
      const open = hasEvidence ? null : await openReportOnTarget(
        ctx, userId, targetKind, targetId, targetAuxId, reason, note,
      );
      if (open !== null) {
        if (blockReportedUser) {
          await blockRelationship(ctx, userId, target.reported_user_id, open);
        } else if (leaveRelationship) {
          await endRelationshipForPair(ctx, target.pair_id, userId, "reported");
        }
        return { report_id: open };
      }

      const now = nowIso();
      const reportId = newUuid();
      // An enrolled account's content is sealed. The server keeps what it knows about the target and
      // the evidence the reporter chose, and never a copy of the content it cannot read.
      const sealed = hasEvidence || target.evidence_revision !== null ||
        Object.values(target.snapshot).some((value) => typeof value === "string" && value.startsWith("p1.")) ||
        await encryptionRequired(ctx, userId) || await encryptionRequired(ctx, target.reported_user_id);
      const disclosed = await storeReportEvidence(ctx, {
        reporterUserId: userId, reportId, target, evidence, targetId, targetAuxId, operationId,
      });
      await ctx.db.insert("content_reports", {
        id: reportId,
        reporter_user_id: userId,
        reported_user_id: target.reported_user_id,
        couple_id: target.couple_id,
        pair_id: target.pair_id,
        reason: reason as Reason,
        note,
        status: "submitted",
        block_requested: blockReportedUser,
        leave_requested: leaveRelationship,
        created_at: now,
        updated_at: now,
      });
      const ifKind = <T>(kind: string, value: T) => (targetKind === kind ? value : undefined);
      await ctx.db.insert("content_report_targets", {
        report_id: reportId,
        target_kind: targetKind as "daily_answer",
        daily_answer_id: ifKind("daily_answer", targetId),
        memory_id: ifKind("memory", targetId),
        memory_note_id: ifKind("memory_note", targetId),
        memory_media_id: ifKind("memory_media", targetId),
        message_id: ifKind("thread_message", targetId),
        message_media_message_id: ifKind("thread_message_media", targetId),
        message_media_asset_id: ifKind("thread_message_media", targetAuxId),
        widget_drawing_revision_id: ifKind("widget_drawing_revision", targetId),
        media_asset_id: ifKind("media_asset", targetId),
        profile_user_id: ifKind("profile", targetId),
        conduct_user_id: ifKind("conduct", targetId),
        letter_id: ifKind("letter", targetId),
        created_at: now,
      });
      await ctx.db.insert("report_snapshots", {
        report_id: reportId,
        snapshot: {
          schema_version: 1,
          report_id: reportId,
          target: sealed ? contentFreeSnapshot(target.snapshot) : target.snapshot,
          ...(disclosed ? { reporter_evidence: disclosed } : {}),
          reporter_user_id: userId,
          reported_user_id: target.reported_user_id,
          couple_id: target.couple_id,
          pair_id: target.pair_id,
          reason,
          note: note ?? null,
          created_at: now,
        },
        created_at: now,
      });
      if (!sealed) await enqueueReportSnapshotAssets(ctx, reportId, target.reported_user_id, target.snapshot);
      await addPairSafetyWarningFlag(ctx, target.pair_id, reportId);
      await alertAdminsOfNewCase(ctx, "content_report");

      if (blockReportedUser) {
        await blockRelationship(ctx, userId, target.reported_user_id, reportId);
      } else if (leaveRelationship) {
        await endRelationshipForPair(ctx, target.pair_id, userId, "reported");
      }
      return { report_id: reportId };
    },
  );
  if (hasEvidence) await assertReportEvidence(ctx, userId, stored.report_id, operationId, evidence);
  return stored.report_id;
}

/** The target, when the signed-in reporter may report it. */
async function requireReportableTarget(
  ctx: QueryCtx,
  userId: string,
  targetKind: string,
  targetId: string,
  targetAuxId: string | undefined,
): Promise<ResolvedReportTarget> {
  const target = await resolveContentReportTarget(ctx, userId, targetKind, targetId, targetAuxId);
  if (!target) {
    return fail("22023", "report target was not found");
  }
  if (target.reported_user_id === userId) {
    fail("23514", "users cannot report themselves");
  }
  if (!(await canReportRelationshipContent(ctx, target.couple_id, userId))) {
    fail("42501", "report target is not connected to a reportable relationship");
  }
  return target;
}

const targetArgs = {
  p_target_kind: v.string(),
  p_target_id: v.string(),
  p_target_aux_id: v.optional(v.union(v.null(), v.string())),
};

/**
 * The sealed content of a target the reporter may report, for the evidence preview their phone
 * decrypts. Null when they cannot report it. Holds only what their normal reads already return.
 */
export const get_report_evidence_source = readerQuery("reports:get_report_evidence_source", {
  args: targetArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const targetKind = args.p_target_kind.trim().toLowerCase();
    const targetId = uuidArg(args.p_target_id);
    const target = await resolveContentReportTarget(ctx, userId, targetKind, targetId, optionalUuidArg(args.p_target_aux_id));
    if (!target || target.reported_user_id === userId || !(await canReportRelationshipContent(ctx, target.couple_id, userId))) {
      return null;
    }
    return await reportEvidenceSource(ctx, target, targetId);
  },
});

/**
 * An upload URL for one independently sealed file. It becomes readable evidence only when
 * `submit_leave_and_report` accepts the matching disclosure and its one-file opening.
 */
export const create_report_evidence_upload = mutation({
  args: { ...targetArgs, p_source_media_asset_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const targetKind = args.p_target_kind.trim().toLowerCase();
    const target = await requireReportableTarget(
      ctx, userId, targetKind, uuidArg(args.p_target_id), optionalUuidArg(args.p_target_aux_id),
    );
    await requireDisclosableMedia(ctx, target, uuidArg(args.p_source_media_asset_id));
    await consumeRateLimit(ctx, "mediaUpload", userId);
    return { upload_url: await ctx.storage.generateUploadUrl() };
  },
});

/** Port of the public `submit_leave_and_report` wrapper. */
export const submit_leave_and_report = mutation({
  args: reportArgs,
  handler: (ctx, args) => submitContentReport(ctx, args, true),
});
