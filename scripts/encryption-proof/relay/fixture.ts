// Run by ./run from an ignored directory at the same depth as this source.
// Auth and scheduling are synthetic. Enrollment, pairing, ticket and revocation handlers are real.
import { spawn } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { once } from "node:events";
import { createServer, request } from "node:http";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { makeFunctionReference } from "convex/server";
import { ConvexError, type Value } from "convex/values";
import { test, expect, vi } from "vitest";
import { api, internal } from "../../../backend/convex/_generated/api";
import { newTest, createSignedInUser, addDevice, grantLifetime, type TestUser } from "../../../backend/convex/test.setup";
import { pair } from "../../../backend/convex/encryptionTrust.testing";

const reads = new Set([
  "encryption:directory_state", "encryption:device_request",
  "encryptionHistory:released_page", "encryptionHistory:read_page",
]);
const writes = new Set([
  "encryption:create_vault", "encryption:replace_vault", "encryption:request_device",
  "encryption:approve_device", "encryption:propose_epoch", "encryption:accept_epoch",
  "encryptionHistory:store_page",
]);
const rooms = new Map([
  ["widget:create_widget_live_ticket", "canvas"],
  ["calls:create_call_live_ticket", "call"],
  ["games:create_game_live_ticket", "draw_and_guess"],
  ["appPresence:create_presence_live_ticket", "presence"],
]);
const relay = new URL(process.env.PAEONIA_LIVE_RELAY_URL!);
const revoke = new URL("/revoke", relay.href.replace(/^ws:/, "http:"));
const call = randomUUID();
const nextCall = randomUUID();

async function expectNoUnsignedAccess(user: TestUser) {
  await expect(user.as.mutation(api.widget.create_widget_live_ticket, {})).rejects.toThrow(/42501/);
  await expect(user.as.mutation(api.appPresence.create_presence_live_ticket, {})).rejects.toThrow(/42501/);
  await expect(user.as.mutation(api.games.create_game_live_ticket, { p_kind: "draw_and_guess" }))
    .rejects.toThrow(/42501/);
}

async function assertRefused(ticket: string) {
  // A standard WebSocket opening handshake exposes the HTTP status on refusal.
  const endpoint = new URL(relay);
  endpoint.protocol = "http:";
  await new Promise<void>((done, reject) => {
    const upgrade = request(endpoint, {
      headers: {
        Authorization: "Bearer " + ticket,
        Connection: "Upgrade",
        Upgrade: "websocket",
        "Sec-WebSocket-Version": "13",
        "Sec-WebSocket-Key": randomBytes(16).toString("base64"),
      },
    });
    upgrade.once("error", reject);
    upgrade.once("upgrade", (_, socket) => {
      socket.destroy();
      reject(new Error("Old ticket remained usable"));
    });
    upgrade.once("response", (response) => {
      response.resume();
      response.statusCode === 403 ? done() : reject(new Error("Unexpected reconnect status"));
    });
    upgrade.end();
  });
}

test("two Swift devices enroll, verify, exchange authenticated frames and recover after key loss", async () => {
  expect(relay.hostname).toEqual("127.0.0.1");
  expect(relay.protocol).toEqual("ws:");
  // Only run the revoke_rooms job. In particular do not send any call pushes.
  vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
  const fetchLocal = globalThis.fetch;
  let revoked = false;
  vi.stubGlobal("fetch", async (url: string, init: RequestInit) => {
    if (String(url) !== revoke.href || init.method !== "POST") throw Error("Unexpected outbound request");
    const res = await fetchLocal(url, { ...init, redirect: "error" });
    revoked = res.status === 204;
    return res;
  });
  const t = newTest({ enforceLimits: true });
  const alice = await createSignedInUser(t);
  const bob = await createSignedInUser(t);
  await grantLifetime(t, alice.userId);
  const first = await addDevice(t, alice.userId);
  const second = await addDevice(t, bob.userId);
  const people = new Map<string, TestUser>();
  const login = (user: TestUser) => {
    const token = randomUUID();
    people.set("Bearer " + token, user);
    return { token, id: user.userId };
  };
  const fixture = { alice: login(alice), bob: login(bob), call, nextCall };
  const schedule = () => t.run(async (ctx) => {
    const jobs = await ctx.db.system.query("_scheduled_functions").collect();
    return jobs.filter((job) => job.name.endsWith(":revoke_rooms") && job.state.kind === "pending");
  });
  let couple: string | undefined;
  let beforeReplacement = 0;
  let cutoff = 0;
  const seen = new Map<string, Set<string>>();
  const stale: string[] = [];
  let refusal = false;
  let replacements = 0;
  let replacementSigner: { archive_id: string; id: string } | undefined;
  let fault: unknown;

  async function dispatch(user: TestUser, kind: string, path: string, args: Record<string, Value>) {
    if (user === alice && kind === "mutation") {
      // The two synthetic actors use the same public pairing and call APIs as the app.
      if (path === "fixture:pair") {
        couple = await pair(alice, bob);
        return true;
      }
      if (path === "fixture:ring") {
        const currentCall = replacements ? nextCall : call;
        const ringing = await alice.as.mutation(api.calls.start_call, {
          p_call_id: currentCall, p_device_id: first.id, p_video: false,
        });
        expect(ringing.outcome).toBe("ringing");
        const respondingDevice = replacements ? await addDevice(t, bob.userId) : second;
        await bob.as.mutation(api.calls.answer_call, { p_call_id: currentCall, p_device_id: respondingDevice.id });
        if (replacements) {
          // The same synthetic login can read again only with a verified device.
          await expectNoUnsignedAccess(bob);
          await expect(bob.as.mutation(api.calls.create_call_live_ticket, { p_call_id: currentCall }))
            .rejects.toThrow(/42501/);
        } else {
          beforeReplacement = (await schedule()).length;
        }
        return true;
      }
      if (path === "fixture:revoke" && couple && cutoff > 0) {
        await t.action(internal.liveRelay.revoke_rooms, { couple_id: couple, revoked_at: cutoff });
        expect(revoked).toBe(true);
        for (const ticket of stale) await assertRefused(ticket);
        return true;
      }
    }

    if (kind === "query" && reads.has(path)) {
      return await user.as.query(makeFunctionReference<"query">(path), args);
    }
    if (kind !== "mutation" || (!writes.has(path) && !rooms.has(path))) {
      throw Error("Unexpected API method in local fixture");
    }
    const value = await user.as.mutation(makeFunctionReference<"mutation">(path), args);
    if (path === "encryption:replace_vault") {
      replacements++;
      expect(user === bob).toBe(true);
      const { archive_id, id } = args.device as { archive_id: string; id: string };
      replacementSigner = { archive_id, id };
      // No fresh ticket until the two accounts have accepted the replacement.
      for (const member of [alice, bob]) await expectNoUnsignedAccess(member);
      await expect(alice.as.mutation(api.calls.create_call_live_ticket, { p_call_id: call }))
        .rejects.toThrow(/call_not_live/);
      refusal = true;
    }
    if (path === "encryption:accept_epoch" && replacements) {
      const jobs = await schedule();
      expect(jobs.length).toBeGreaterThan(beforeReplacement);
      expect(jobs.at(-1)?.args[0]).toMatchObject({ couple_id: couple });
      // Model a delayed POST. A newly issued connection must survive that original cutoff.
      cutoff = Date.now();
      await delay(5);
    }
    if (rooms.has(path)) {
      const claims = JSON.parse(Buffer.from(value.ticket.split(".")[0], "base64url").toString());
      expect(value.url === relay.href && claims.c === couple && claims.u === user.userId).toBe(true);
      expect(claims.ep).toMatch(/^[0-9a-f-]{36}$/);
      expect(claims.ch ?? "canvas").toBe(rooms.get(path));
      if (user === bob && replacementSigner) {
        // Check the Swift proof against the newly certified device and the ticket it obtained.
        const { archive_id, id } = replacementSigner;
        const context = ["read1", claims.u, archive_id, id, claims.c, claims.ep, path].join(".");
        expect(typeof args.p_reader === "string" && args.p_reader.startsWith(context + ".")).toBe(true);
      }
      const tickets = seen.get(claims.ep) ?? new Set<string>();
      tickets.add(user.userId + path);
      seen.set(claims.ep, tickets);
      if (!cutoff) stale.push(value.ticket);
    }
    return value;
  }

  // Only a test HTTP adapter. Convex functions run through convex-test's public API handles.
  const server = createServer(async (req, res) => {
    res.setHeader("content-type", "application/json");
    const user = people.get(req.headers.authorization ?? "");
    if (req.method !== "POST" || !user || !/^\/api\/(mutation|query)$/.test(req.url ?? "")) {
      res.writeHead(403).end();
      return;
    }
    try {
      const chunks = [];
      for await (const data of req) chunks.push(data);
      const { path, args } = JSON.parse(Buffer.concat(chunks).toString());
      const value = await dispatch(user, req.url!.slice(5), path, args);
      res.end(JSON.stringify({ status: "success", value: value ?? null }));
    } catch (error) {
      if (error instanceof ConvexError && error.data.code === "42501") {
        res.end(JSON.stringify({ status: "error", errorData: error.data }));
        return;
      }
      fault ??= error;
      res.end(JSON.stringify({ status: "error", errorMessage: "Local fixture failure" }));
    }
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const address = server.address();
  if (!address || typeof address === "string") throw Error("Missing listener");
  const device = spawn(resolve("swift/.build/debug/RelayProof"), {
    stdio: ["pipe", "inherit", "inherit"], env: { HOME: process.env.HOME, TMPDIR: process.env.TMPDIR },
  });
  const deadline = AbortSignal.timeout(45_000);
  deadline.addEventListener("abort", () => device.kill(), { once: true });
  try {
    device.stdin.end(JSON.stringify({ ...fixture, host: "http://127.0.0.1:" + address.port }));
    const [code] = await once(device, "exit");
    if (fault) throw fault;
    expect(code).toBe(0);
    expect(replacements).toBe(1);
    expect(refusal && revoked).toBe(true);
    expect(stale.length).toBe(rooms.size * 2);
    expect([...seen.values()].map((set) => set.size)).toEqual([rooms.size * 2, rooms.size * 2]);
  } finally {
    device.kill();
    server.closeAllConnections();
    server.close();
    vi.useRealTimers();
    vi.unstubAllGlobals();
  }
});
