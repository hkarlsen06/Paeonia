import { v } from "convex/values";
import { query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { alertAdminsOfNewCase } from "./lib/adminAlerts";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { fail, uniqueViolation } from "./lib/errors";
import { uuidArg } from "./lib/ids";
import { isUsableMediaAsset } from "./lib/mediaAssetState";
import { MAX_PROBLEM_REPORT_LENGTH, MAX_PROBLEM_REPORT_SCREENSHOTS } from "./lib/problemReports";
import { consumeRateLimit } from "./lib/rateLimits";
import { nowIso } from "./lib/time";
import { problemReportDiagnostics } from "./lib/validators";

// Report a problem, in the You tab. The person writes what went wrong, can attach screenshots, and sees
// their reports with the developer's status and reply. `lib/problemReports.ts` has the rules.

/** The most of a person's reports the app lists, newest first. */
const LIST_LIMIT = 100;
/** The longest a diagnostics value may be. Each is a short fact about the phone. */
const MAX_DIAGNOSTIC_LENGTH = 100;

/**
 * Sends a problem report. `p_report_id` is the client's, so the screenshots, uploaded first with the
 * `problem_report_screenshot` purpose, can name it as their parent. Returns the report id.
 */
export const send_problem_report = mutation({
  args: {
    ...clientOperationArgs,
    p_report_id: v.string(),
    p_message: v.string(),
    p_screenshot_asset_ids: v.array(v.string()),
    p_diagnostics: problemReportDiagnostics,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const reportId = uuidArg(args.p_report_id);
    const message = args.p_message.trim();
    if (message === "") fail("23514", "problem report message is required");
    if (Array.from(message).length > MAX_PROBLEM_REPORT_LENGTH) fail("23514", "problem report message is too long");
    const assetIds = args.p_screenshot_asset_ids.map(uuidArg);
    if (assetIds.length > MAX_PROBLEM_REPORT_SCREENSHOTS) fail("23514", "problem report has too many screenshots");
    if (new Set(assetIds).size !== assetIds.length) fail("23514", "problem report screenshots repeat");
    const diagnostics = args.p_diagnostics;
    for (const value of Object.values(diagnostics)) {
      if (typeof value === "string" && Array.from(value).length > MAX_DIAGNOSTIC_LENGTH) {
        fail("23514", "problem report diagnostics value is too long");
      }
    }

    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "send_problem_report",
        scope: "problem_reports",
        request: ["send_problem_report", reportId, message, assetIds, diagnostics],
      }),
      async () => {
        await consumeRateLimit(ctx, "problemReport", userId);
        await assertNoPendingAccountDeletion(ctx, userId);
        if (await getByUuid(ctx, "problem_reports", reportId)) uniqueViolation("problem_reports_id_unique_idx");
        for (const assetId of assetIds) {
          const asset = await getByUuid(ctx, "media_assets", assetId);
          if (
            !asset ||
            asset.owner_user_id !== userId ||
            asset.upload_purpose !== "problem_report_screenshot" ||
            asset.reserved_parent_kind !== "problem_report" ||
            asset.reserved_parent_id !== reportId ||
            asset.upload_status !== "finalized" ||
            !isUsableMediaAsset(asset)
          ) {
            fail("42501", "problem report screenshot is not available");
          }
        }
        const now = nowIso();
        await ctx.db.insert("problem_reports", {
          id: reportId,
          user_id: userId,
          message,
          diagnostics,
          status: "submitted",
          created_at: now,
          updated_at: now,
        });
        for (const [index, assetId] of assetIds.entries()) {
          await ctx.db.insert("problem_report_screenshots", {
            report_id: reportId,
            media_asset_id: assetId,
            sort_order: index,
            created_at: now,
          });
        }
        await alertAdminsOfNewCase(ctx, "problem_report");
        return { id: reportId };
      },
    );
  },
});

/** The caller's reports, newest first, at most 100, each with its status and the developer's reply. */
export const list_my_problem_reports = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const reports = await ctx.db
      .query("problem_reports")
      .withIndex("by_user_id_created_at", (q) => q.eq("user_id", userId))
      .order("desc")
      .take(LIST_LIMIT);
    return reports.map((report) => ({
      id: report.id,
      message: report.message,
      status: report.status,
      reply: report.reply ?? null,
      replied_at: report.replied_at ?? null,
      reply_seen: report.reply_seen ?? true,
      created_at: report.created_at,
    }));
  },
});

/** Marks every reply the caller has not seen as seen, which clears the badge on the You tab. */
export const mark_problem_report_replies_seen = mutation({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const unseen = await ctx.db
      .query("problem_reports")
      .withIndex("by_user_id_reply_seen", (q) => q.eq("user_id", userId).eq("reply_seen", false))
      .collect();
    for (const report of unseen) await ctx.db.patch(report._id, withUpdatedAt({ reply_seen: true }));
    return { changed: unseen.length };
  },
});
