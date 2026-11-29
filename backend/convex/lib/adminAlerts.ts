import { adminClerkUserIds } from "./admins";
import type { WriterCtx } from "./db";
import { enqueueNotificationForUser } from "./notifications";

const ALERT_WINDOW_MS = 15 * 60 * 1000;

/** What an admin is told waits for them. The push says which kind and nothing else. */
export type AdminCaseKind = "content_report" | "correction_request" | "problem_report";

/**
 * Queues one push to every admin when a report, a correction request or a problem report is filed,
 * so it is seen within the three working days the privacy policy promises. The payload holds only
 * the kind of case: never who filed it, about whom, or what it says. The admin reads the case in the
 * admin area (`admin:list_open_reports`, `admin:list_open_correction_requests`,
 * `admin:list_open_problem_reports`), which lists every open case, so one push per kind in each
 * `ALERT_WINDOW_MS` is enough. Many accounts filing at once then cannot flood the admins' phones.
 */
export async function alertAdminsOfNewCase(ctx: WriterCtx, caseKind: AdminCaseKind): Promise<void> {
  const window = Math.floor(Date.now() / ALERT_WINDOW_MS);
  for (const clerkUserId of adminClerkUserIds()) {
    const admin = await ctx.db
      .query("users")
      .withIndex("by_clerk_user_id", (q) => q.eq("clerk_user_id", clerkUserId))
      .unique();
    if (!admin) continue;
    await enqueueNotificationForUser(ctx, {
      recipient_user_id: admin.id,
      kind: "admin_case_opened",
      payload: { type: "admin_case_opened", case_kind: caseKind },
      dedupe_key: `admin_case_opened:${caseKind}:${window}`,
    });
  }
}
