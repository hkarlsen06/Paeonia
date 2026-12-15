import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { deleteUserProblemReports } from "./lib/problemReports";
import { failure, op, setMediaEnv, uploadAsset, type UploadSpec } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, newTest, type TestConvex, type TestUser } from "./test.setup";

const ADMIN_SUBJECT = "user_admin";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-11-29T12:00:00.000Z"));
  vi.stubEnv("PAEONIA_ADMIN_CLERK_USER_IDS", ADMIN_SUBJECT);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

const diagnostics = {
  app_version: "1.4",
  app_build: "212",
  os_version: "27.1",
  device_model: "iPhone17,1",
  app_language: "nb",
  locale: "nb_NO",
  time_zone: "Europe/Oslo",
  text_size: "large",
  appearance: "dark" as const,
  voice_over: false,
  reduce_motion: true,
  low_power_mode: false,
  notifications: "allowed",
};

const screenshot = (reportId: string): UploadSpec => ({
  kind: "problem_report",
  purpose: "problem_report_screenshot",
  mediaType: "image",
  extension: "jpg",
  mime: "image/jpeg",
  parentId: reportId,
});

function sendAs(user: TestUser, reportId: string, assetIds: string[] = [], message = "The chat froze when I sent a photo") {
  return user.as.mutation(api.problemReports.send_problem_report, {
    ...op(),
    p_report_id: reportId,
    p_message: message,
    p_screenshot_asset_ids: assetIds,
    p_diagnostics: diagnostics,
  });
}

/** Uploads a screenshot and sends a report with it, like the app. */
async function report(t: TestConvex, user: TestUser) {
  const reportId = newUuid();
  const upload = await uploadAsset(t, user, screenshot(reportId));
  await sendAs(user, reportId, [upload.assetId]);
  return { reportId, assetId: upload.assetId };
}

const listOf = (user: TestUser) => user.as.query(api.problemReports.list_my_problem_reports, {});

describe("sending", () => {
  test("anyone signed in sends a report with screenshots and sees it in their list", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, { name: "Someone" });
    const { reportId } = await report(t, user);

    expect(await listOf(user)).toEqual([
      expect.objectContaining({
        id: reportId,
        message: "The chat froze when I sent a photo",
        status: "submitted",
        reply: null,
        reply_seen: true,
      }),
    ]);
    expect(await listOf(await createSignedInUser(t, {}))).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a report cannot carry someone else's screenshot or an upload for something else", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    const stranger = await createSignedInUser(t, {});
    const reportId = newUuid();
    const theirs = await uploadAsset(t, stranger, screenshot(reportId));
    expect((await failure(sendAs(user, reportId, [theirs.assetId]))).code).toBe("42501");

    const otherReport = await uploadAsset(t, user, screenshot(newUuid()));
    expect((await failure(sendAs(user, reportId, [otherReport.assetId]))).code).toBe("42501");

    const profilePhoto = await uploadAsset(t, user, {
      ...screenshot(user.userId),
      kind: "profile_photo",
      purpose: "profile_photo",
    });
    expect((await failure(sendAs(user, reportId, [profilePhoto.assetId]))).code).toBe("42501");
    expect((await failure(sendAs(user, reportId, [], "   "))).code).toBe("23514");
    expect(await listOf(user)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a report accepts granular notification settings alongside legacy Paeonia 1.0 payloads", async () => {
    const t = newTest();
    const admin = await createSignedInUser(t, { subject: ADMIN_SUBJECT, name: "Admin" });
    const user = await createSignedInUser(t, {});
    const reportId = newUuid();
    const granularDiagnostics = {
      ...diagnostics,
      notifications_alert: "enabled",
      notifications_alert_style: "banner",
      notifications_lock_screen: "disabled",
      notifications_center: "enabled",
      notifications_sound: "enabled",
      notifications_badge: "enabled",
      notifications_scheduled_delivery: "enabled",
      notifications_time_sensitive: "disabled",
      notifications_show_previews: "when_authenticated",
    };
    await user.as.mutation(api.problemReports.send_problem_report, {
      ...op(),
      p_report_id: reportId,
      p_message: "Pushes are going to summary instead of lock screen",
      p_screenshot_asset_ids: [],
      p_diagnostics: granularDiagnostics,
    });
    const open = await admin.as.query(api.admin.list_open_problem_reports, {});
    expect(open).toEqual([expect.objectContaining({ id: reportId, diagnostics: granularDiagnostics })]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("account deletion takes the reports and queues their screenshots for deletion", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    const { assetId } = await report(t, user);
    await t.run((ctx) => deleteUserProblemReports(ctx, user.userId));

    const left = await t.run(async (ctx) => ({
      reports: await ctx.db.query("problem_reports").collect(),
      links: await ctx.db.query("problem_report_screenshots").collect(),
      asset: await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique(),
    }));
    expect(left.reports).toEqual([]);
    expect(left.links).toEqual([]);
    expect(left.asset?.storage_delete_status).toBe("pending");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("the developer's side", () => {
  test("everyone but an admin is refused", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    const { reportId } = await report(t, user);

    expect((await failure(user.as.query(api.admin.list_open_problem_reports, {}))).code).toBe("42501");
    expect((await failure(user.as.mutation(api.admin.get_problem_report_screenshots, { p_report_id: reportId }))).code).toBe("42501");
    expect(
      (await failure(user.as.mutation(api.admin.update_problem_report, { p_report_id: reportId, p_status: "solved" }))).code,
    ).toBe("42501");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a support link survives cutover only while the person’s report still includes the screenshot", async () => {
    const t = newTest();
    const admin = await createSignedInUser(t, { subject: ADMIN_SUBJECT, name: "Admin" });
    const { reportId, assetId } = await report(t, await createSignedInUser(t, {}));
    vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
    const [screenshot] = await admin.as.mutation(api.admin.get_problem_report_screenshots, { p_report_id: reportId });
    const url = new URL(screenshot.signed_url);
    const read = () => t.fetch(url.pathname + url.search);
    const response = await read();
    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toContain("no-store");
    await t.run(async ctx => {
      const item = await ctx.db.query("problem_report_screenshots")
        .withIndex("by_media_asset_id", q => q.eq("media_asset_id", assetId)).unique();
      await ctx.db.delete(item!._id);
    });
    expect((await read()).status).toBe(404);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a reply reaches the person as a push and a badge on the You tab until they open their reports", async () => {
    const t = newTest();
    const admin = await createSignedInUser(t, { subject: ADMIN_SUBJECT, name: "Admin" });
    const couple = await createCouple(t);
    await addDevice(t, couple.first.userId, { locale: "nb-NO" });
    const { reportId, assetId } = await report(t, couple.first);

    const open = await admin.as.query(api.admin.list_open_problem_reports, {});
    expect(open).toEqual([expect.objectContaining({ id: reportId, diagnostics, screenshot_count: 1, user_id: couple.first.userId })]);
    const links = await admin.as.mutation(api.admin.get_problem_report_screenshots, { p_report_id: reportId });
    expect(links).toEqual([expect.objectContaining({ media_asset_id: assetId, width: 100, height: 80 })]);
    expect((await t.query(internal.admin.operator_inbox, {})).problem_reports.count).toBe(1);

    const reply = "Thanks. This is fixed in the next update.";
    expect(
      await admin.as.mutation(api.admin.update_problem_report, { p_report_id: reportId, p_status: "solved", p_reply: reply }),
    ).toEqual({ changed: true });
    expect(await listOf(couple.first)).toEqual([expect.objectContaining({ status: "solved", reply, reply_seen: false })]);
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ more: 1, icon: 1 });
    expect((await t.query(internal.admin.operator_inbox, {})).problem_reports.count).toBe(0);
    expect(await admin.as.query(api.admin.list_open_problem_reports, {})).toEqual([]);

    const pushes = await t.run(async (ctx) =>
      (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "problem_report_replied"),
    );
    expect(pushes).toEqual([
      expect.objectContaining({
        recipient_user_id: couple.first.userId,
        title: "Du har fått svar på rapporten din",
        payload: expect.objectContaining({ deeplink: "paeonia://settings/problem-reports", report_id: reportId }),
      }),
    ]);
    expect(JSON.stringify(pushes)).not.toContain(reply);

    await couple.first.as.mutation(api.problemReports.mark_problem_report_replies_seen, {});
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ more: 0, icon: 0 });
    expect(
      await admin.as.mutation(api.admin.update_problem_report, { p_report_id: reportId, p_status: "solved", p_reply: reply }),
    ).toEqual({ changed: false });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the operator command sets the status, and a report under investigation still waits", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    const { reportId } = await report(t, user);
    const update = (args: { p_status?: "investigating" | "skipped"; p_reply?: string }) =>
      t.mutation(internal.admin.operator_update_problem_report, { p_report_id: reportId, p_operator: "hjalmar", ...args });

    expect(await update({ p_status: "investigating" })).toBe(true);
    expect((await t.query(internal.admin.operator_inbox, {})).problem_reports.count).toBe(1);
    expect(await update({ p_status: "skipped" })).toBe(true);
    expect((await t.query(internal.admin.operator_inbox, {})).problem_reports.count).toBe(0);
    expect((await failure(update({}))).code).toBe("23514");
    const audit = await t.run((ctx) => ctx.db.query("admin_audit_log").collect());
    expect(audit.map((row) => [row.action, row.target_user_id, row.case_id])).toEqual([
      ["problem_report_updated", user.userId, reportId],
      ["problem_report_updated", user.userId, reportId],
    ]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
