import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { answeredRound, seedQuestion } from "./dailyChat.setup";
import { enrollPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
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

/** A couple whose members seal like the app: every message is refused otherwise. */
async function newCouple(t: TestConvex) {
  const couple = await createCouple(t);
  const pair = await enrollPair(t, couple);
  return { ...couple, first: pair.alice, second: pair.bob };
}
type Member = Awaited<ReturnType<typeof newCouple>>["first"];

/**
 * The arguments of a message the app would send on `route`: the text (when it has some) sealed for this
 * send, and the proof of where it goes. A message with media is named for the parent of its first asset.
 */
async function sealedArgs(
  user: Member, route: string,
  options: { text?: string; media?: { assetId: string; parentId: string }[]; viewOnce?: boolean; reply?: string } = {},
) {
  const operation = op();
  const revision = operation.p_client_operation_id;
  const media = options.media ?? [];
  const id = media[0]?.parentId ?? revision;
  const body = options.text === undefined ? undefined : await user.seal("thread_body", id, revision, options.text);
  const links = await sha256Hex([options.reply ?? "", media.map((m) => m.assetId).join(","), options.viewOnce ? "1" : "0"].join("|"));
  const digest = await sha256Hex([route, id, links, body ? await sha256Hex(body) : "-"].join("|"));
  return {
    ...operation,
    ...(body === undefined ? {} : { p_body: body }),
    ...(media.length ? { p_media_asset_ids: media.map((m) => m.assetId) } : {}),
    ...(options.viewOnce ? { p_view_once: true } : {}),
    p_message_auth: await user.seal("thread_send", digest, revision, "1"),
  };
}

const viewOncePhoto = async (t: TestConvex, user: Member, coupleId: string) => {
  const upload = await uploadAsset(t, user, photo(coupleId, "thread_message_media", "thread_media"));
  return { assetId: upload.assetId, parentId: upload.parentId };
};

/** The couple chat, with a view-once photo that `first` sent. */
async function setup(t: TestConvex) {
  const couple = await newCouple(t);
  const [{ thread_id: threadId }] = await couple.first.as.mutation(api.threads.create_couple_thread_with_message, {
    ...await sealedArgs(couple.first, `couple:${couple.coupleId}`, { text: "hello" }),
    p_couple_id: couple.coupleId,
  });
  const upload = await viewOncePhoto(t, couple.first, couple.coupleId);
  const [sent] = await couple.first.as.mutation(api.threads.send_thread_message, {
    ...await sealedArgs(couple.first, `thread:${threadId}`, { media: [upload], viewOnce: true }),
    p_thread_id: threadId,
  });
  return { couple, threadId, messageId: sent.message_id as string, assetId: upload.assetId, upload };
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
    const first = await viewOncePhoto(t, couple.first, couple.coupleId);
    const second = await viewOncePhoto(t, couple.first, couple.coupleId);
    const send = async (options: NonNullable<Parameters<typeof sealedArgs>[2]>) =>
      couple.first.as.mutation(api.threads.send_thread_message, {
        ...await sealedArgs(couple.first, `thread:${threadId}`, { viewOnce: true, ...options }), p_thread_id: threadId,
        ...(options.reply ? { p_reply_to_message_id: messageId } : {}),
      });
    expect((await failure(send({ text: "look", media: [first] }))).code).toBe("23514");
    expect((await failure(send({ media: [first, second] }))).code).toBe("23514");
    expect((await failure(send({ media: [first], reply: `message:${messageId}` }))).code).toBe("23514");
    expect((await failure(send({ text: "look" }))).code).toBe("23514");
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(2);
  });

  test("refuses a view-once message that is not sealed for this send", async () => {
    const t = newTest();
    const { couple, threadId } = await setup(t);
    const photoFor = await viewOncePhoto(t, couple.first, couple.coupleId);
    const send = (args: Record<string, unknown>) =>
      couple.first.as.mutation(api.threads.send_thread_message, { ...args, p_thread_id: threadId, p_view_once: true, p_media_asset_ids: [photoFor.assetId] } as never);
    expect((await failure(send(op()))).code).toBe("42501");
    // A proof for the same photo sent without the view-once mark, or to another chat.
    const plain = await sealedArgs(couple.first, `thread:${threadId}`, { media: [photoFor] });
    expect((await failure(send(plain))).code).toBe("42501");
    const elsewhere = await sealedArgs(couple.first, `thread:${newUuid()}`, { media: [photoFor], viewOnce: true });
    expect((await failure(send(elsewhere))).code).toBe("42501");
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(2);
  });
});

describe("starting a chat with a view-once message", () => {
  test("starts a question's chat once both answered, and refuses strangers and text", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const question = await seedQuestion(t);
    await answeredRound(t, couple, question, { at: "2026-10-09T12:00:00.000Z" });
    const upload = await viewOncePhoto(t, couple.first, couple.coupleId);
    const start = async (user: Member, options: Parameters<typeof sealedArgs>[2] = {}) =>
      user.as.mutation(api.threads.create_daily_question_thread_with_message, {
        ...await sealedArgs(user, `daily:${question.id}`, { media: [upload], viewOnce: true, ...options }),
        p_couple_id: couple.coupleId,
        p_question_id: question.id,
      });

    const stranger = await createSignedInUser(t);
    expect((await failure(stranger.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...op(), p_couple_id: couple.coupleId, p_question_id: question.id, p_media_asset_ids: [upload.assetId], p_view_once: true,
    }))).code).toBe("42501");
    expect((await failure(start(couple.first, { text: "look" }))).code).toBe("23514");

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
        ...await sealedArgs(user, `thread:${threadId}`, { text: "wow", reply: `message:${messageId}` }),
        p_thread_id: threadId,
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
