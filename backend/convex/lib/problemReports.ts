import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx, WriterCtx } from "./db";
import { problemReportsDeepLink } from "./deepLinks";
import { queueOrphanedMediaAssetForDelete } from "./mediaOrphans";
import { enqueueNotificationForUser } from "./notifications";

// Problem reports: what someone tells the developer about a bug from the You tab, with up to
// `MAX_PROBLEM_REPORT_SCREENSHOTS` screenshots and the facts the app adds about the phone. The
// developer sets a status and can reply (`admin.ts`). The reply reaches the person as a push and a
// badge on the You tab until they open their reports.

export const MAX_PROBLEM_REPORT_LENGTH = 4000;
export const MAX_PROBLEM_REPORT_SCREENSHOTS = 4;
export const MAX_PROBLEM_REPORT_REPLY_LENGTH = 4000;
/** A report waits for the developer while it has one of these statuses. */
export const OPEN_PROBLEM_REPORT_STATUSES = ["submitted", "investigating"] as const;
/** Statuses the developer sets. A report starts as `submitted` and never goes back to it. */
export type ProblemReportDecision = "investigating" | "solved" | "skipped";

export async function problemReportScreenshots(
  ctx: ReaderCtx,
  reportId: string,
): Promise<Doc<"problem_report_screenshots">[]> {
  return await ctx.db
    .query("problem_report_screenshots")
    .withIndex("by_report_id_sort_order", (q) => q.eq("report_id", reportId))
    .collect();
}

/** Deletes a report and its screenshot links, and queues the screenshots for deletion. */
export async function deleteProblemReport(ctx: WriterCtx, report: Doc<"problem_reports">): Promise<void> {
  const screenshots = await problemReportScreenshots(ctx, report.id);
  for (const screenshot of screenshots) await ctx.db.delete(screenshot._id);
  await ctx.db.delete(report._id);
  for (const screenshot of screenshots) await queueOrphanedMediaAssetForDelete(ctx, screenshot.media_asset_id);
}

/** Every report the person sent goes with their account. */
export async function deleteUserProblemReports(ctx: WriterCtx, userId: string): Promise<void> {
  const reports = await ctx.db
    .query("problem_reports")
    .withIndex("by_user_id_created_at", (q) => q.eq("user_id", userId))
    .collect();
  for (const report of reports) await deleteProblemReport(ctx, report);
}

/** Tells the person that the developer replied. The push names neither the report nor the reply. */
export async function queueProblemReportReplyPush(ctx: WriterCtx, report: Doc<"problem_reports">): Promise<void> {
  await enqueueNotificationForUser(ctx, {
    recipient_user_id: report.user_id,
    kind: "problem_report_replied",
    payload: {
      type: "problem_report_replied",
      route: "problem_reports",
      deeplink: problemReportsDeepLink,
      report_id: report.id,
    },
    dedupe_key: `problem_report_replied:${report.id}:${report.replied_at}`,
  });
}
