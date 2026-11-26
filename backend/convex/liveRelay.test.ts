import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { hmacSha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { createCouple, newTest, type TestConvex } from "./test.setup";

const leave = () => ({
  p_client_operation_id: newUuid(),
  p_client_id: newUuid(),
  p_client_sequence: 1,
  p_local_created_at: new Date().toISOString(),
});

const scheduledRevocations = async (t: TestConvex) =>
  (await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect()))
    .filter((job) => job.name === "liveRelay:revoke_presence")
    .map((job) => job.args[0]);

describe("closing a couple's relay rooms", () => {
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

  test("ending a relationship posts a signed revocation to the relay, dated after the end", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await couple.first.as.mutation(api.relationship.leave_relationship, leave())).toBe(true);
    const endedAt = (await t.run((ctx) => ctx.db.query("couples").collect()))[0].ended_at!;
    const scheduled = await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect());
    const revoke = scheduled.find((job) => job.name === "liveRelay:revoke_couple");
    expect(revoke?.args[0]).toEqual({ couple_id: couple.coupleId, ended_at: endedAt });

    await t.action(internal.liveRelay.revoke_couple, { couple_id: couple.coupleId, ended_at: endedAt });
    const [url, init] = fetchMock.mock.calls.at(-1)!;
    expect(url).toBe("https://relay.example.test/revoke");
    expect(init.method).toBe("POST");
    const token = (init.headers as Record<string, string>).Authorization.replace(/^Bearer /, "");
    const [payload, signature] = token.split(".");
    expect(signature).toBe(await hmacSha256Hex("relay-secret", payload));
    const claims = JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/")));
    expect(claims).toMatchObject({ c: couple.coupleId, rv: true });
    // Dated once the end has committed, never before it.
    expect(claims.at).toBeGreaterThanOrEqual(Date.parse(endedAt));
  });

  test("a couple that is together again is left alone", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.action(internal.liveRelay.revoke_couple, { couple_id: couple.coupleId, ended_at: new Date().toISOString() });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  test("turning \"Show when I'm here\" on or off closes the couple's presence room only", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.appPresence.set_shows_presence, { p_shows: true });
    expect(await scheduledRevocations(t)).toEqual([]);

    await couple.first.as.mutation(api.appPresence.set_shows_presence, { p_shows: false });
    expect(await scheduledRevocations(t)).toEqual([{ couple_id: couple.coupleId }]);
    await t.action(internal.liveRelay.revoke_presence, { couple_id: couple.coupleId });
    const [url, init] = fetchMock.mock.calls.at(-1)!;
    expect(url).toBe("https://relay.example.test/revoke");
    const token = (init.headers as Record<string, string>).Authorization.replace(/^Bearer /, "");
    const claims = JSON.parse(atob(token.split(".")[0].replace(/-/g, "+").replace(/_/g, "/")));
    expect(claims).toMatchObject({ c: couple.coupleId, rv: true, ch: "presence" });
  });

  test("a failed revocation tries again", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await couple.first.as.mutation(api.relationship.leave_relationship, leave())).toBe(true);
    const endedAt = (await t.run((ctx) => ctx.db.query("couples").collect()))[0].ended_at!;
    fetchMock.mockImplementation(async () => new Response("down", { status: 503 }));
    vi.spyOn(console, "warn").mockImplementation(() => {});
    await t.action(internal.liveRelay.revoke_couple, { couple_id: couple.coupleId, ended_at: endedAt });
    const scheduled = await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect());
    const retry = scheduled.map((job) => job.args[0]).find((args) => args.attempt === 1);
    expect(retry).toMatchObject({ couple_id: couple.coupleId, ended_at: endedAt });
    // The retry signs the same time as the first try.
    expect(retry.revoked_at).toBeGreaterThanOrEqual(Date.parse(endedAt));
  });
});
