import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { answeredRound, seedQuestion } from "./dailyChat.setup";
import { failure, op, photo, setMediaEnv, uploadAsset } from "./media.testing";
import { createCouple, createSignedInUser, newTest, type TestConvex, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const minutes = (count: number) => vi.setSystemTime(new Date(Date.now() + count * 60_000));
const days = (count: number) => vi.setSystemTime(new Date(Date.now() + count * 86_400_000));

/** The couple chat, with a view-once photo that `first` sent. */
async function setup(t: TestConvex) {
  const couple = await createCouple(t);
  const [{ thread_id: threadId }] = await couple.first.as.mutation(api.threads.create_couple_thread_with_message, {
    ...op(),
    p_couple_id: couple.coupleId,
    p_body: "hello",
  });
  const upload = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
  const [sent] = await couple.first.as.mutation(api.threads.send_thread_message, {
    ...op(),
    p_thread_id: threadId,
    p_media_asset_ids: [upload.assetId],
    p_view_once: true,
  });
  return { couple, threadId, messageId: sent.message_id as string, assetId: upload.assetId };
}

const act = (user: TestUser, messageId: string, action: "open" | "save" | "screenshot") =>
  user.as.mutation(api.threads.act_on_view_once_message, { ...op(), p_message_id: messageId, p_action: action });

const messageRow = async (user: TestUser, threadId: string, messageId: string) =>
  (await user.as.query(api.threads.get_thread_messages, { p_thread_id: threadId, p_limit: 50 })).messages.find(
    (message: { message_id: string }) => message.message_id === messageId,
  );

const signedUrl = (user: TestUser, assetId: string) =>
  user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: assetId, p_expires_in_seconds: 300 });

const assetOf = (t: TestConvex, assetId: string) =>
  t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique());

const linksOf = (t: TestConvex, messageId: string) =>
  t.run((ctx) => ctx.db.query("thread_message_media").withIndex("by_message_id_sort_order", (q) => q.eq("message_id", messageId)).collect());

const serveTarget = (t: TestConvex, assetId: string) => t.query(internal.media.get_media_serve_target, { media_asset_id: assetId });

describe("sending a view-once message", () => {
  test("stores an unopened message that expires in 30 days", async () => {
    const t = newTest();
    const { couple, threadId, messageId, assetId } = await setup(t);
    const row = await messageRow(couple.second, threadId, messageId);
    expect(row).toMatchObject({ view_once: "unopened", saved_by_user_id: null, screenshot_at: null, body: null, media_asset_ids: [assetId] });
    const stored = await t.run((ctx) => ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId)).unique());
    expect(Date.parse(stored!.view_once_expires_at!) - Date.parse(stored!.created_at)).toBe(30 * 86_400_000);
  });

  test("refuses text, a reply and two assets", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await setup(t);
    const first = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    const second = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    const send = (args: Record<string, unknown>) =>
      couple.first.as.mutation(api.threads.send_thread_message, { ...op(), p_thread_id: threadId, p_view_once: true, ...args });
    expect((await failure(send({ p_body: "look", p_media_asset_ids: [first.assetId] }))).code).toBe("23514");
    expect((await failure(send({ p_media_asset_ids: [first.assetId, second.assetId] }))).code).toBe("23514");
    expect((await failure(send({ p_media_asset_ids: [first.assetId], p_reply_to_message_id: messageId }))).code).toBe("23514");
    expect((await failure(send({ p_body: "look" }))).code).toBe("23514");
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(2);
  });
});

describe("starting a chat with a view-once message", () => {
  test("starts a question's chat once both answered, and refuses strangers and text", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const question = await seedQuestion(t);
    await answeredRound(t, couple, question, { at: "2026-10-09T12:00:00.000Z" });
    const upload = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    const start = (user: TestUser, args: Record<string, unknown> = {}) =>
      user.as.mutation(api.threads.create_daily_question_thread_with_message, {
        ...op(),
        p_couple_id: couple.coupleId,
        p_question_id: question.id,
        p_media_asset_ids: [upload.assetId],
        p_view_once: true,
        ...args,
      });

    const stranger = await createSignedInUser(t);
    expect((await failure(start(stranger))).code).toBe("42501");
    expect((await failure(start(couple.first, { p_body: "look" }))).code).toBe("23514");

    const [sent] = await start(couple.first);
    const row = await messageRow(couple.second, sent.thread_id, sent.message_id);
    expect(row).toMatchObject({ view_once: "unopened", body: null, media_asset_ids: [upload.assetId] });
  });
});

describe("act_on_view_once_message", () => {
  test("someone outside the couple is refused for every action", async () => {
    const t = newTest();
    const { messageId } = await setup(t);
    const stranger = await createSignedInUser(t, { name: "Stranger" });
    for (const action of ["open", "save", "screenshot"] as const) {
      expect((await failure(act(stranger, messageId, action))).code).toBe("42501");
    }
  });

  test("the sender cannot open it or report a screenshot of it", async () => {
    const t = newTest();
    const { couple, messageId } = await setup(t);
    expect((await failure(act(couple.first, messageId, "open"))).code).toBe("42501");
    expect((await failure(act(couple.first, messageId, "screenshot"))).code).toBe("42501");
  });

  test("the partner opens it, and ten minutes later its media is unlinked and no signed URL works", async () => {
    const t = newTest();
    const { couple, threadId, messageId, assetId } = await setup(t);
    const [before] = await signedUrl(couple.second, assetId);
    expect(before.media_asset_id).toBe(assetId);
    expect((await failure(signedUrl(couple.first, assetId))).code).toBe("42501");

    await act(couple.second, messageId, "open");
    await act(couple.second, messageId, "open");
    expect(await messageRow(couple.second, threadId, messageId)).toMatchObject({ view_once: "opened", media: [], media_asset_ids: [] });
    expect(await messageRow(couple.first, threadId, messageId)).toMatchObject({ view_once: "opened", media: [], media_asset_ids: [] });
    expect((await failure(signedUrl(couple.second, assetId))).code).toBe("42501");
    expect(await linksOf(t, messageId)).toHaveLength(1);
    // The link signed before the open no longer downloads.
    expect(await serveTarget(t, assetId)).toBeNull();

    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await linksOf(t, messageId)).toHaveLength(0);
    expect(await assetOf(t, assetId)).toMatchObject({ storage_delete_status: "pending" });
    expect(await serveTarget(t, assetId)).toBeNull();
    expect(await messageRow(couple.second, threadId, messageId)).toMatchObject({ view_once: "opened", media: [], media_states: [] });
  });

  test("a screenshot is recorded once, and only for the partner", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await setup(t);
    await act(couple.second, messageId, "open");
    await act(couple.second, messageId, "screenshot");
    const first = (await messageRow(couple.first, threadId, messageId))?.screenshot_at;
    expect(first).toEqual(expect.any(String));
    minutes(1);
    await act(couple.second, messageId, "screenshot");
    expect((await messageRow(couple.first, threadId, messageId))?.screenshot_at).toBe(first);
  });

  test("a keep inside the save window makes it a normal message", async () => {
    const t = newTest();
    const { couple, threadId, messageId, assetId } = await setup(t);
    await act(couple.second, messageId, "open");
    minutes(9);
    await act(couple.second, messageId, "save");
    await act(couple.second, messageId, "save");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await messageRow(couple.first, threadId, messageId)).toMatchObject({
      view_once: null,
      saved_by_user_id: couple.second.userId,
      media_asset_ids: [assetId],
    });
    expect(await linksOf(t, messageId)).toHaveLength(1);
    expect(await assetOf(t, assetId)).toMatchObject({ storage_delete_status: "none" });
    expect((await signedUrl(couple.first, assetId))[0].media_asset_id).toBe(assetId);
  });

  test("a keep after the save window is refused as gone", async () => {
    const t = newTest();
    const { couple, messageId } = await setup(t);
    await act(couple.second, messageId, "open");
    minutes(11);
    expect((await failure(act(couple.second, messageId, "save"))).code).toBe("view_once_gone");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await failure(act(couple.second, messageId, "save"))).code).toBe("view_once_gone");
  });

  test("the sender keeps it before the partner opens it", async () => {
    const t = newTest();
    const { couple, threadId, messageId, assetId } = await setup(t);
    await act(couple.first, messageId, "save");
    expect(await messageRow(couple.second, threadId, messageId)).toMatchObject({ view_once: null, saved_by_user_id: couple.first.userId });
    expect((await signedUrl(couple.first, assetId))[0].media_asset_id).toBe(assetId);
    expect((await signedUrl(couple.second, assetId))[0].media_asset_id).toBe(assetId);
    // A partner's open that was queued behind the keep does nothing.
    await act(couple.second, messageId, "open");
    expect(await messageRow(couple.second, threadId, messageId)).toMatchObject({ view_once: null });
  });

  test("nobody can reply to it, since a quote would show the picture", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await setup(t);
    for (const user of [couple.first, couple.second]) {
      const reply = user.as.mutation(api.threads.send_thread_message, {
        ...op(),
        p_thread_id: threadId,
        p_body: "wow",
        p_reply_to_message_id: messageId,
      });
      expect((await failure(reply)).code).toBe("23514");
    }
  });

    test("the sender cannot keep it once the partner opened it", async () => {
    const t = newTest();
    const { couple, messageId } = await setup(t);
    await act(couple.second, messageId, "open");
    expect((await failure(act(couple.first, messageId, "save"))).code).toBe("view_once_gone");
  });
});

describe("expire-view-once-messages", () => {
  test("an unopened message loses its media after 30 days", async () => {
    const t = newTest();
    const { couple, threadId, messageId, assetId } = await setup(t);
    days(29);
    await t.mutation(internal.viewOnce.expire_view_once_messages, {});
    expect(await messageRow(couple.second, threadId, messageId)).toMatchObject({ view_once: "unopened" });

    days(2);
    await t.mutation(internal.viewOnce.expire_view_once_messages, {});
    expect(await messageRow(couple.second, threadId, messageId)).toMatchObject({ view_once: "expired", media: [], media_asset_ids: [] });
    expect(await linksOf(t, messageId)).toHaveLength(0);
    expect(await assetOf(t, assetId)).toMatchObject({ storage_delete_status: "pending" });
    expect(await serveTarget(t, assetId)).toBeNull();
    expect((await failure(act(couple.second, messageId, "open"))).code).toBe("view_once_gone");
    expect((await failure(act(couple.first, messageId, "save"))).code).toBe("view_once_gone");
  });

  test("a message past its time is gone before the cron runs", async () => {
    const t = newTest();
    const { couple, messageId, assetId } = await setup(t);
    days(31);
    expect((await failure(act(couple.second, messageId, "open"))).code).toBe("view_once_gone");
    expect((await failure(signedUrl(couple.second, assetId))).code).toBe("42501");
  });
});
