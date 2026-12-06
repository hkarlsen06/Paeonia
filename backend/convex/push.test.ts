import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { internal } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { insertNotificationOutbox } from "./lib/notifications";
import { addDevice, createSignedInUser, modules, newTest, type TestConvex } from "./test.setup";

// Stands in for APNs at the socket: every HTTP/2 session the drain opens, and every request on it.
const apns = vi.hoisted(() => ({ sessions: [] as string[], requests: 0, inFlight: 0, maxInFlight: 0 }));
vi.mock("node:http2", async () => {
  const { EventEmitter } = await import("node:events");
  return {
    connect(url: string) {
      apns.sessions.push(url);
      const session = Object.assign(new EventEmitter(), {
        closed: false,
        destroyed: false,
        close() {
          session.closed = true;
        },
        request() {
          apns.requests += 1;
          apns.inFlight += 1;
          apns.maxInFlight = Math.max(apns.maxInFlight, apns.inFlight);
          const stream = Object.assign(new EventEmitter(), {
            setEncoding() {},
            setTimeout() {},
            close() {},
            end() {
              void Promise.resolve().then(() => {
                stream.emit("response", { ":status": 200, "apns-id": newUuid() });
                apns.inFlight -= 1;
                stream.emit("close");
              });
            },
          });
          return stream;
        },
      });
      return session;
    },
  };
});

const cleanups: (() => void)[] = [];
const APNS_ENV = ["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_PRIVATE_KEY"] as const;

beforeEach(async () => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
  Object.assign(apns, { sessions: [], requests: 0, inFlight: 0, maxInFlight: 0 });
  // A real signing key, so the provider token is signed as in production.
  const key = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", key.privateKey));
  process.env.APNS_KEY_ID = "KEY1234567";
  process.env.APNS_TEAM_ID = "TEAM123456";
  process.env.APNS_PRIVATE_KEY = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----`;
});
afterEach(() => {
  vi.useRealTimers();
  for (const name of APNS_ENV) delete process.env[name];
  for (const cleanup of cleanups.splice(0)) cleanup();
});

type Registered = { isMutation?: boolean; _handler?: (...args: unknown[]) => unknown };

/** Counts the scheduled jobs and the mutations the backend runs from here on, by function name. */
async function countFunctions() {
  const counts = { scheduled: new Map<string, number>(), mutations: new Map<string, number>() };
  const bump = (map: Map<string, number>, name: string) => map.set(name, (map.get(name) ?? 0) + 1);
  for (const [path, load] of Object.entries(modules)) {
    for (const [name, value] of Object.entries((await load()) as Record<string, Registered>)) {
      const handler = value?._handler;
      if (!value?.isMutation || typeof handler !== "function") continue;
      const label = `${path.replace(/^\.\/|\.ts$/g, "")}:${name}`;
      value._handler = (...args: unknown[]) => {
        bump(counts.mutations, label);
        return handler(...args);
      };
      cleanups.push(() => {
        value._handler = handler;
      });
    }
  }
  const global = globalThis as unknown as { Convex: { syscall: unknown; asyncSyscall: (op: string, json: string) => Promise<string>; jsSyscall: unknown } };
  const original = global.Convex;
  global.Convex = {
    get syscall() {
      return original.syscall;
    },
    get jsSyscall() {
      return original.jsSyscall;
    },
    get asyncSyscall() {
      const call = original.asyncSyscall;
      return (op: string, json: string) => {
        if (op === "1.0/schedule") bump(counts.scheduled, (JSON.parse(json) as { name?: string }).name ?? "?");
        return call(op, json);
      };
    },
  };
  cleanups.push(() => {
    global.Convex = original;
  });
  const total = (map: Map<string, number>) => [...map.values()].reduce((sum, value) => sum + value, 0);
  return {
    scheduled: () => total(counts.scheduled),
    mutations: () => total(counts.mutations),
    report: () => ({ scheduled: Object.fromEntries(counts.scheduled), mutations: Object.fromEntries(counts.mutations) }),
  };
}

async function receiver(t: TestConvex) {
  const user = await createSignedInUser(t, { name: "Receiver" });
  const phones = [await addDevice(t, user.userId, { token: "phone-a" }), await addDevice(t, user.userId, { token: "phone-b" })];
  return { user, phones };
}

/** Queues `count` alerts, alternating between a phone on the sandbox host and one on production. */
async function queue(t: TestConvex, { user, phones }: Awaited<ReturnType<typeof receiver>>, count: number, scheduledFor?: string) {
  await t.run(async (ctx) => {
    for (let index = 0; index < count; index += 1) {
      const phone = phones[index % phones.length];
      await insertNotificationOutbox(ctx, {
        recipient_user_id: user.userId,
        target_device_id: phone.id,
        push_token_hash: phone.push_token_hash,
        apns_environment: index % 2 === 0 ? "sandbox" : "production",
        kind: "memory_created",
        payload: { type: "memory_created", route: "memories" },
        dedupe_key: newUuid(),
        title: "Alex",
        body: "Open Paeonia to see it.",
        scheduled_for: scheduledFor,
      });
    }
  });
}

const outbox = (t: TestConvex) => t.run((ctx) => ctx.db.query("notification_outbox").collect());
const sentCount = async (t: TestConvex) => (await outbox(t)).filter((row) => row.sent_at !== undefined).length;

/** Runs what is due now. The test's transaction clock runs a few milliseconds ahead of the wall clock. */
async function runDueNow(t: TestConvex) {
  await vi.advanceTimersByTimeAsync(10);
  await t.finishInProgressScheduledFunctions();
}

test("a burst of pushes goes out over one connection per APNs host, in a few scheduled jobs and mutations", async () => {
  const t = newTest();
  const target = await receiver(t);
  const counts = await countFunctions();
  const burst = 200;
  await queue(t, target, burst);
  await runDueNow(t);

  console.log(JSON.stringify({ burst, sessions: apns.sessions.length, maxInFlight: apns.maxInFlight, ...counts.report() }));
  expect(await sentCount(t)).toBe(burst);
  expect(apns.requests).toBe(burst);
  expect(apns.sessions.sort()).toEqual(["https://api.push.apple.com", "https://api.sandbox.push.apple.com"]);
  expect(apns.maxInFlight).toBeGreaterThan(1);
  expect(counts.scheduled()).toBe(1);
  expect(counts.mutations()).toBeLessThan(burst / 10);
});

test("a lone push goes out at once, and one queued for later waits until it is due", async () => {
  const t = newTest();
  const target = await receiver(t);
  await queue(t, target, 1, "2026-10-10T12:05:00.000Z");
  await queue(t, target, 1);
  await runDueNow(t);
  expect(await sentCount(t)).toBe(1);

  await vi.advanceTimersByTimeAsync(5 * 60_000 - 1_000);
  await t.finishInProgressScheduledFunctions();
  expect(await sentCount(t)).toBe(1);
  await vi.advanceTimersByTimeAsync(1_000);
  await t.finishInProgressScheduledFunctions();
  const late = (await outbox(t)).find((row) => row.scheduled_for === "2026-10-10T12:05:00.000Z")!;
  expect(late.sent_at! >= late.scheduled_for).toBe(true);
  expect(apns.requests).toBe(2);
});

test("a push a dead drain claimed goes out once, after its lease, from the drain the watchdog starts", async () => {
  const t = newTest();
  const target = await receiver(t);
  await queue(t, target, 1);
  // The drain claims the row and dies before it sends, and its scheduled job is gone with it.
  const [row] = await outbox(t);
  await t.mutation(internal.pushQueue.claim_pushes, { pushes: [{ kind: "app", outbox_id: row.id }] });
  await t.run(async (ctx) => {
    const drain = await ctx.db.query("push_drain").unique();
    await ctx.scheduler.cancel(drain!.job_id);
  });

  await vi.advanceTimersByTimeAsync(20 * 60_000);
  await t.finishInProgressScheduledFunctions();
  expect(await sentCount(t)).toBe(0);
  await t.mutation(internal.pushQueue.revive_push_drain, {});
  await runDueNow(t);
  expect(await sentCount(t)).toBe(1);
  expect(apns.requests).toBe(1);
  expect((await outbox(t))[0].send_attempts).toBe(2);
});
