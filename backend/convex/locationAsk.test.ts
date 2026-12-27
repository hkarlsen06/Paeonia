import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
// "Ask for location": who may ask and when, how an ask ends, and that the asker never learns of a "Not now".
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import type { PreparedNotification } from "./lib/apns";
import { newUuid } from "./lib/ids";
import { failure, sealedSharingChoice, sealedThreadSend } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import { addDevice, createCouple, setLocationSharing, type TestConvex, type TestUser } from "./test.setup";

const START = Date.parse("2026-12-25T12:00:00.000Z");
const HOUR = 3_600_000;
const DAY = 24 * HOUR;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(START));
});
afterEach(() => {
  vi.useRealTimers();
});

type Asker = Pick<TestUser, "as">;
const ask = async (user: Asker, id = newUuid()) => {
  await user.as.mutation(api.locationAsk.ask_for_location, { p_message_id: id });
  return id;
};
const decline = (user: Asker, id: string) => user.as.mutation(api.locationAsk.decline_location_ask, { p_message_id: id });
const offer = (user: Asker) => user.as.query(api.locationAsk.get_location_ask, {});
const iconOf = async (user: Asker) => (await user.as.query(api.badges.get_badges, {})).icon;
const showsAsks = (t: TestConvex, userId: string) =>
  t.run(async (ctx) => {
    for (const device of await ctx.db.query("user_devices").collect()) {
      if (device.user_id === userId) await ctx.db.patch(device._id, { takes_location_asks: true });
    }
  });

/** Alice shares and Bob does not, and Bob's app shows asks. */
async function setup() {
  const p = await encryptedPair();
  await addDevice(p.t, p.alice.userId);
  await addDevice(p.t, p.bob.userId);
  await showsAsks(p.t, p.bob.userId);
  await setLocationSharing(p.t, p.coupleId, p.alice.userId, "on");
  return p;
}

/** Everything the app reads that could tell `user` how the ask is going. */
async function seenBy(user: Asker) {
  const threads = await user.as.query(api.threads.get_conversation_threads, {});
  const thread = threads.find((row) => row.last_message_location_ask)!;
  const page = await user.as.query(api.threads.get_thread_messages, { p_thread_id: thread.thread_id, p_limit: 10, p_newest: 10 });
  return { ask: thread.last_message_location_ask, page, offer: await offer(user), unread: thread.has_unread };
}

describe("asking", () => {
  test("needs the asker to share, the partner not to, and an app that shows the ask", async () => {
    const p = await setup();
    expect((await failure(ask(p.bob))).code).toBe("55000");
    expect((await offer(p.bob)).can_ask).toBe(false);
    const outsider = (await createCouple(p.t, { entitled: false })).first;
    expect((await failure(ask(outsider))).code).toBe("42501");

    // A paused partner still has sharing on, so nothing offers to ask them.
    await setLocationSharing(p.t, p.coupleId, p.bob.userId, "on");
    expect((await offer(p.alice)).can_ask).toBe(false);
    expect((await failure(ask(p.alice))).code).toBe("55000");
  });

  test("a partner whose app is older cannot be asked", async () => {
    const p = await encryptedPair();
    await addDevice(p.t, p.bob.userId);
    await setLocationSharing(p.t, p.coupleId, p.alice.userId, "on");
    expect((await offer(p.alice)).can_ask).toBe(false);
    expect((await failure(ask(p.alice))).code).toBe("55000");
  });

  test("waits for the partner in the chat, once, with one alert", async () => {
    const p = await setup();
    // The same person also uses an older build that cannot show the question.
    const older = await addDevice(p.t, p.bob.userId);
    expect(await offer(p.alice)).toEqual({ can_ask: true, is_open: false, next_ask_at: null });
    const id = await ask(p.alice);
    await ask(p.alice, id);
    expect((await failure(ask(p.alice))).code).toBe("55000");
    const sent = await deliverDuePushes(p.t);
    expect(sent.some((push) => push.target_device_id === older.id)).toBe(false);
    expect(sent.map((push) => [push.title, push.body])).toEqual([
      ["Your partner", "Asked for your location. You can answer in your chat."],
    ]);
    expect(await iconOf(p.bob)).toBe(1);
    expect(await iconOf(p.alice)).toBe(0);
    expect((await failure(decline(p.alice, id))).code).toBe("42501");
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("answering", () => {
  test("a not now looks to the asker like an ask nobody saw, until it runs out and after", async () => {
    const p = await setup();
    const id = await ask(p.alice);
    const before = await seenBy(p.alice);
    const exportedChat = () => Promise.all(["conversation_threads", "thread_messages"].map(async (table) => {
      const page = await p.t.query(internal.dataExport.export_rows, {
        user_id: p.alice.userId, table, scope_value: p.coupleId, cursor: null,
      });
      return page.rows;
    }));
    const copy = await exportedChat();
    expect(copy).toMatchObject([[{ kind: "couple" }], [{ id, location_ask: { state: "asked" } }]]);
    vi.setSystemTime(new Date(START + HOUR));
    await decline(p.bob, id);
    expect(await seenBy(p.alice)).toEqual(before);
    expect(await exportedChat()).toEqual(copy);
    expect((await seenBy(p.bob)).ask?.state).toBe("declined");
    expect(await iconOf(p.bob)).toBe(0);
    expect((await failure(ask(p.alice))).code).toBe("55000");

    vi.setSystemTime(new Date(START + DAY));
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await seenBy(p.alice)).ask?.state).toBe("expired");
    const { is_open, next_ask_at } = await offer(p.alice);
    expect(is_open).toBe(false);
    // Seven days from when the ask ran out, not from the answer.
    expect(Math.floor((Date.parse(next_ask_at!) - START) / 1000)).toBe((8 * DAY) / 1000);
    vi.setSystemTime(new Date(START + 8 * DAY - HOUR));
    expect((await failure(ask(p.alice))).code).toBe("55000");
    vi.setSystemTime(new Date(START + 8 * DAY + HOUR));
    await ask(p.alice);
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an answered ask sends no late alert", async () => {
    const p = await setup();
    await decline(p.bob, await ask(p.alice));
    expect((await deliverDuePushes(p.t)).filter((push) => push.payload.type === "location_asked")).toEqual([]);
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("turning sharing on accepts it, also after a not now", async () => {
    const p = await setup();
    await decline(p.bob, await ask(p.alice));
    await sealedSharingChoice(p, p.bob);
    expect((await seenBy(p.alice)).ask?.state).toBe("accepted");
    expect((await seenBy(p.bob)).ask?.state).toBe("accepted");
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an asker who stops sharing takes the ask back", async () => {
    const p = await setup();
    await ask(p.alice);
    await sealedSharingChoice(p, p.alice, { enabled: false });
    expect((await seenBy(p.bob)).ask?.state).toBe("expired");
    expect(await iconOf(p.bob)).toBe(0);
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

type Pair = Awaited<ReturnType<typeof setup>>;
const MINUTE = 60_000;
const write = async (p: Pair, sender: Pair["bob"]) => {
  const [sent] = await sender.as.mutation(api.threads.create_couple_thread_with_message, {
    ...(await sealedThreadSend(sender, `couple:${p.coupleId}`)), p_couple_id: p.coupleId,
  });
  return sent!;
};
const chatOf = async (user: Asker, after: { p_updated_after?: string; p_cursor_thread_id?: string } = {}) =>
  (await user.as.query(api.threads.get_conversation_threads, after)).find((row) => row.kind === "couple");
/** Opens the couple chat, which reads through its newest message. */
const openChat = async (user: Asker) => {
  const chat = (await chatOf(user))!;
  await user.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: chat.thread_id, p_message_id: chat.last_message_id! });
};

/** All the server gives Alice's phones about the chat and the ask, and the pushes that went to them. */
async function reaches(p: Pair, pushed: PreparedNotification[]) {
  const chat = await chatOf(p.alice);
  const sent = await deliverDuePushes(p.t);
  const outbox = await p.t.run((ctx) => ctx.db.query("notification_outbox").collect());
  const devices = await p.t.run((ctx) => ctx.db.query("user_devices").collect());
  const phones = devices.filter((device) => device.user_id === p.alice.userId).map((device) => device.id);
  pushed.push(...sent.filter((push) => phones.includes(push.target_device_id)));
  return {
    chat,
    page: chat && await p.alice.as.query(api.threads.get_thread_messages, { p_thread_id: chat.thread_id, p_limit: 10, p_newest: 10 }),
    offer: await offer(p.alice),
    badges: await p.alice.as.query(api.badges.get_badges, {}),
    presence: await p.alice.as.query(api.chatPresence.get_chat_presence, { p_couple_id: p.coupleId, p_subject_kind: "couple" }),
    pushes: [...pushed],
    queued: outbox.filter((row) => row.recipient_user_id === p.alice.userId).map((row) => [row.kind, row.scheduled_for, row.payload]),
  };
}

/** Leaves out what is random in every run, and numbers the ids in the order they show up. */
function comparable(steps: unknown): unknown {
  const random = new Set(["digest", "window", "body", "last_message_body", "message_auth", "last_message_auth", "push_token", "push_token_hash"]);
  const ids = new Map<string, string>();
  const text = JSON.stringify(steps, (key, value) => (random.has(key) ? undefined : value));
  return JSON.parse(text.replace(/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/g, (id) => {
    if (!ids.has(id)) ids.set(id, `id ${ids.size}`);
    return ids.get(id)!;
  }));
}

describe("what the asker can notice", () => {
  type Plan = { unread: boolean; writes?: "before" | "after"; ends: "runs out" | "yes" };
  const plans: Plan[] = [true, false].flatMap((unread) => [undefined, "before", "after"].flatMap((writes) =>
    (["runs out", "yes"] as const).map((ends) => ({ unread, writes: writes as Plan["writes"], ends }))));

  /** Bob writes, Alice asks from the Us tab, Bob opens the chat and answers "Not now" or nothing. */
  async function run(plan: Plan, declines: boolean) {
    vi.setSystemTime(new Date(START));
    const p = await setup();
    const steps: Record<string, Awaited<ReturnType<typeof reaches>>> = {};
    const pushed: PreparedNotification[] = [];
    const step = async (name: string, minute: number, act: () => Promise<unknown>) => {
      vi.setSystemTime(new Date(START + minute * MINUTE));
      await act();
      steps[name] = await reaches(p, pushed);
    };
    let id = "";
    await step("wrote", 0, () => write(p, p.bob));
    if (!plan.unread) await openChat(p.alice);
    await step("start", 1, async () => {});
    await step("asked", 2, async () => { id = await ask(p.alice); });
    await step("opened", 10, () => openChat(p.bob));
    if (plan.writes === "before") await step("wrote before", 15, () => write(p, p.bob));
    await step("answered", 20, async () => { if (declines) await decline(p.bob, id); });
    if (plan.writes === "after") await step("wrote after", 25, () => write(p, p.bob));
    if (plan.ends === "yes") await step("yes", 30, () => sealedSharingChoice(p, p.bob));
    await step("ended", 24 * 60 + 2, () => p.t.mutation(internal.locationAsk.expire_location_ask, { message_id: id }));
    await step("read", 24 * 60 + 10, () => openChat(p.alice));
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
    return steps;
  }

  test.each(plans)("a not now and no answer are the same: $unread, $writes, $ends", async (plan) => {
    const declined = await run(plan, true);
    const ignored = await run(plan, false);
    expect(comparable(declined)).toEqual(comparable(ignored));
    // The answer itself changes nothing at all, digests and sealed text included.
    const before = declined[plan.writes === "before" ? "wrote before" : "opened"]!;
    const { badges, ...rest } = declined.answered!;
    expect(rest).toEqual({ ...before, badges: undefined });
    expect(badges).toEqual(before.badges);

    let unread = plan.unread;
    for (const [name, { chat, badges: { icon }, pushes }] of Object.entries(declined).slice(1)) {
      if (name.startsWith("wrote")) {
        unread = true;
        // A real message still moves the chat up, and its alert carries the number.
        expect(chat!.last_message_at).toBe(new Date(START + (name === "wrote before" ? 15 : 25) * MINUTE).toISOString());
        expect(chat!.last_message_location_ask).toBeUndefined();
        expect(pushes.at(-1)).toMatchObject({ badge: 1, payload: { type: "thread_message_sent" } });
      }
      if (name === "read") unread = false;
      expect([name, chat!.has_unread, icon]).toEqual([name, unread, unread ? 1 : 0]);
    }
  });

  test("the partner's own mark waits, goes when they read it or say not now, and reaches their other phones", async () => {
    const p = await setup();
    await write(p, p.bob);
    vi.setSystemTime(new Date(START + MINUTE));
    const id = await ask(p.alice);
    // Both have something waiting in the one chat.
    expect([(await chatOf(p.alice))!.has_unread, await iconOf(p.alice)]).toEqual([true, 1]);
    const waiting = (await chatOf(p.bob))!;
    expect([waiting.has_unread, await iconOf(p.bob)]).toEqual([true, 1]);

    // Another phone listens from the row it has, and gets the chat again once it is read here.
    const cursor = { p_updated_after: waiting.updated_at, p_cursor_thread_id: waiting.thread_id };
    expect(await chatOf(p.bob, cursor)).toBeUndefined();
    vi.setSystemTime(new Date(START + 10 * MINUTE));
    await openChat(p.bob);
    expect((await chatOf(p.bob, cursor))!.has_unread).toBe(false);
    expect(await iconOf(p.bob)).toBe(0);

    const badgePushes = () => p.t.run(async (ctx) =>
      (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "badge_update").map((row) => row.recipient_user_id));
    await decline(p.bob, id);
    await p.t.finishInProgressScheduledFunctions();
    vi.runOnlyPendingTimers();
    await p.t.finishInProgressScheduledFunctions();
    expect(await badgePushes()).toEqual([p.bob.userId]);
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a not now before the chat counts as read takes the partner's mark away", async () => {
    const p = await setup();
    await decline(p.bob, await ask(p.alice));
    expect([(await chatOf(p.bob))!.has_unread, await iconOf(p.bob)]).toEqual([false, 0]);
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
