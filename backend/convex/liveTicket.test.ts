import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { revokeLiveRooms } from "./liveRelay";
import { nowIso } from "./lib/time";
import { failure } from "./media.testing";
import { createCouple, newTest, type TestConvex, type TestUser } from "./test.setup";

const claimsOf = (ticket: { ticket: string } | null) => {
  const payload = ticket!.ticket.split(".")[0];
  return JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/")));
};
const widgetTicket = (user: TestUser) => user.as.mutation(api.widget.create_widget_live_ticket, {});
const gameTicket = (user: TestUser) => user.as.mutation(api.games.create_game_live_ticket, { p_kind: "draw_and_guess" });

/** Replaces the couple's epoch with a new accepted one, as a rotation does. */
async function rotate(t: TestConvex, coupleId: string) {
  const id = newUuid();
  await t.run(async (ctx) => {
    const current = await ctx.db.query("encryption_epochs").filter((q) => q.eq(q.field("couple_id"), coupleId)).collect();
    const old = current.find((row) => row.ended_at === undefined)!;
    await ctx.db.patch(old._id, { ended_at: nowIso() });
    const { _id, _creationTime, ended_at, ...rest } = old;
    void _id; void _creationTime; void ended_at;
    await ctx.db.insert("encryption_epochs", { ...rest, id, generation: old.generation + 1, predecessor: old.id });
  });
  return id;
}

describe("live relay tickets", () => {
  beforeEach(() => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "relay-secret";
  });
  afterEach(() => {
    delete process.env.PAEONIA_LIVE_RELAY_URL;
    delete process.env.PAEONIA_LIVE_RELAY_SECRET;
  });

  test("an encrypted couple's tickets name the current accepted epoch, so the relay forwards sealed frames only", async () => {
    const { alice, bob, epoch } = await encryptedPair();
    for (const user of [alice, bob]) {
      expect(claimsOf(await widgetTicket(user))).toMatchObject({ u: user.userId, ep: epoch });
      expect(claimsOf(await gameTicket(user))).toMatchObject({ u: user.userId, ch: "draw_and_guess", ep: epoch });
    }
  });

  test("an isolated legacy account outside encryption keeps its plaintext ticket", async () => {
    const t = newTest();
    const { first } = await createCouple(t);
    const claims = claimsOf(await widgetTicket(first));
    expect(claims.ep).toBeUndefined();
  });

  test("an encrypted account never gets a ticket without an epoch, even outside the legacy mode", async () => {
    const t = newTest();
    const { first } = await createCouple(t);
    const legacy = process.env.PAEONIA_LEGACY_UNENROLLED;
    delete process.env.PAEONIA_LEGACY_UNENROLLED;
    try {
      // Not enrolled and no epoch: refused rather than handed a plaintext room.
      expect((await failure(widgetTicket(first))).code).toBe("42501");
    } finally {
      process.env.PAEONIA_LEGACY_UNENROLLED = legacy;
    }
  });

  test("a pending epoch, an ended one, or a reset archive gets no ticket", async () => {
    const { t, alice, bob } = await encryptedPair();
    await t.run(async (ctx) => {
      const epoch = (await ctx.db.query("encryption_epochs").collect())[0];
      await ctx.db.patch(epoch._id, { accepted_by: undefined });
    });
    expect((await failure(widgetTicket(alice))).code).toBe("42501");
    expect((await failure(gameTicket(bob))).code).toBe("42501");

    await t.run(async (ctx) => {
      const epoch = (await ctx.db.query("encryption_epochs").collect())[0];
      await ctx.db.patch(epoch._id, { accepted_by: bob.deviceId, ended_at: nowIso() });
    });
    expect((await failure(widgetTicket(alice))).code).toBe("42501");
    expect((await failure(gameTicket(bob))).code).toBe("42501");
  });

  test("a rotated epoch is named by the next ticket, and an account reset waits for a new epoch", async () => {
    const { t, alice, bob, coupleId, epoch } = await encryptedPair();
    expect(claimsOf(await widgetTicket(alice)).ep).toBe(epoch);
    const next = await rotate(t, coupleId);
    expect(next).not.toBe(epoch);
    expect(claimsOf(await widgetTicket(alice)).ep).toBe(next);
    expect(claimsOf(await gameTicket(bob)).ep).toBe(next);

    // Bob resets his account: his new archive is not the one the epoch was made for.
    await t.run(async (ctx) => {
      const account = (await ctx.db.query("encryption_accounts").collect()).find((row) => row.user_id === bob.userId)!;
      await ctx.db.patch(account._id, { superseded_at: nowIso() });
      const { _id, _creationTime, superseded_at, ...rest } = account;
      void _id; void _creationTime; void superseded_at;
      await ctx.db.insert("encryption_accounts", { ...rest, archive_id: newUuid(), generation: account.generation + 1 });
    });
    expect((await failure(widgetTicket(bob))).code).toBe("42501");
    // Alice still matches the epoch, but her frames will be refused by Bob's phone until the new epoch exists.
    expect(claimsOf(await widgetTicket(alice)).ep).toBe(next);
  });
});

describe("closing every live room when the couple's keys change", () => {
  let fetchMock: ReturnType<typeof vi.fn<(url: string, init: RequestInit) => Promise<Response>>>;

  beforeEach(() => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "relay-secret";
    fetchMock = vi.fn(async () => new Response(null, { status: 204 }));
    vi.stubGlobal("fetch", fetchMock);
  });
  afterEach(() => {
    delete process.env.PAEONIA_LIVE_RELAY_URL;
    delete process.env.PAEONIA_LIVE_RELAY_SECRET;
    vi.unstubAllGlobals();
  });

  test("revokeLiveRooms schedules the revocation from the mutation that changed the keys", async () => {
    const t = newTest();
    const { coupleId } = await createCouple(t);
    await t.run((ctx) => revokeLiveRooms(ctx, coupleId));
    const jobs = (await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect()))
      .filter((job) => job.name === "liveRelay:revoke_rooms");
    expect(jobs.map((job) => job.args[0])).toEqual([{ couple_id: coupleId }]);
  });

  test("revoke_rooms closes every room of the couple, dated after the change", async () => {
    const t = newTest();
    const { coupleId } = await createCouple(t);
    const before = Date.now();
    await t.action(internal.liveRelay.revoke_rooms, { couple_id: coupleId });
    const [url, init] = fetchMock.mock.calls.at(-1)!;
    expect(url).toBe("https://relay.example.test/revoke");
    const token = (init.headers as Record<string, string>).Authorization.replace(/^Bearer /, "");
    const claims = JSON.parse(atob(token.split(".")[0].replace(/-/g, "+").replace(/_/g, "/")));
    expect(claims).toMatchObject({ c: coupleId, rv: true });
    expect(claims.ch).toBeUndefined();
    expect(claims.at).toBeGreaterThanOrEqual(before);
  });

  test("a failed revocation tries again with the same time", async () => {
    const t = newTest();
    const { coupleId } = await createCouple(t);
    fetchMock.mockImplementation(async () => new Response("down", { status: 503 }));
    vi.spyOn(console, "warn").mockImplementation(() => {});
    await t.action(internal.liveRelay.revoke_rooms, { couple_id: coupleId });
    const retry = (await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect()))
      .filter((job) => job.name === "liveRelay:revoke_rooms").map((job) => job.args[0]).find((args) => args.attempt === 1);
    expect(retry).toMatchObject({ couple_id: coupleId });
    expect(typeof retry.revoked_at).toBe("number");
  });
});
