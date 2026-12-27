import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
// "Ask for location": who may ask and when, how an ask ends, and that the asker never learns of a "Not now".
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { failure, sealedSharingChoice } from "./media.testing";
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
