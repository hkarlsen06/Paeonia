"use node";

// APNs delivery. Node, because APNs only speaks HTTP/2. The send-time checks and
// result recording are in pushQueue.ts, the pure request builders in lib/apns.ts.

import { v } from "convex/values";
import { connect, type ClientHttp2Session } from "node:http2";
import { internal } from "./_generated/api";
import { internalAction, type ActionCtx } from "./_generated/server";
import type { ClaimedPush, QueuedPush, SendOutcome } from "./pushQueue";
import {
  apnsHeaders,
  apnsHost,
  buildAppRequest,
  buildLiveActivityRequest,
  buildVoipRequest,
  buildWidgetRequest,
  cachedProviderTokens,
  readApnsConfig,
  sendWithEnvironmentFallback,
  type ApnsEnvironment,
  type ApnsHttpResponse,
  type ApnsSendRequest,
  type ApnsSendResult,
  type ApnsTransport,
} from "./lib/apns";

const REQUEST_TIMEOUT_MS = 20_000;

type ApnsConfig = ReturnType<typeof readApnsConfig>;

/**
 * Provider tokens for every send this Node process runs, keyed by the signing keys. Apple wants one
 * token reused for 20 to 60 minutes and refuses a new one more often than that
 * (`TooManyProviderTokenUpdates`). A process that starts fresh signs a new one.
 */
let providerTokens: { key: string; token: ApnsTransport["providerToken"] } | null = null;

function sharedProviderTokens(config: ApnsConfig): ApnsTransport["providerToken"] {
  const key = JSON.stringify([config.production.keyId, config.production.teamId, config.sandbox.keyId]);
  if (providerTokens?.key !== key) {
    providerTokens = {
      key,
      token: cachedProviderTokens((environment) => (environment === "sandbox" ? config.sandbox : config.production)),
    };
  }
  return providerTokens.token;
}

/**
 * Pooled HTTP/2 sessions per APNs environment across warm Node invocations, avoiding a TCP+TLS+H2
 * handshake on every ring or drain batch. Unref'd while idle so Node actions still exit cleanly.
 */
const sharedSessions = new Map<ApnsEnvironment, ClientHttp2Session>();

function sharedSessionFor(environment: ApnsEnvironment): ClientHttp2Session {
  const existing = sharedSessions.get(environment);
  if (existing && !existing.closed && !existing.destroyed) {
    existing.ref?.();
    return existing;
  }
  const session = connect(`https://${apnsHost(environment)}`);
  const drop = () => {
    if (sharedSessions.get(environment) === session) sharedSessions.delete(environment);
  };
  // An idle session error or GOAWAY must not crash the action; the next request opens a fresh session.
  session.on("error", drop);
  session.on("close", drop);
  session.on("goaway", () => {
    drop();
    session.close();
  });
  sharedSessions.set(environment, session);
  return session;
}

/** One pooled HTTP/2 session per host, shared by every request of one drain or of one call's rings. */
function createTransport(config: ApnsConfig): ApnsTransport & { close(): void } {
  const used = new Set<ApnsEnvironment>();

  return {
    providerToken: sharedProviderTokens(config),
    post(environment, jwt, request: ApnsSendRequest) {
      return new Promise<ApnsHttpResponse>((resolve, reject) => {
        const session = sharedSessionFor(environment);
        used.add(environment);
        const stream = session.request(apnsHeaders(jwt, request));
        let status = 0;
        let apnsId: string | undefined;
        let text = "";
        stream.setEncoding("utf8");
        stream.setTimeout(REQUEST_TIMEOUT_MS, () => stream.close());
        stream.on("response", (headers) => {
          status = Number(headers[":status"] ?? 0);
          const id = headers["apns-id"];
          apnsId = Array.isArray(id) ? id[0] : id;
        });
        stream.on("data", (chunk: string) => {
          text += chunk;
        });
        stream.on("error", reject);
        stream.on("close", () => {
          if (status === 0) {
            reject(new Error("APNs closed the connection without a response"));
            return;
          }
          let reason: string | undefined;
          try {
            const parsed = JSON.parse(text) as { reason?: unknown };
            if (parsed?.reason) reason = String(parsed.reason);
          } catch {
            // Keep the status based reason.
          }
          resolve({ status, apnsId, reason });
        });
        stream.end(request.body);
      });
    },
    close() {
      for (const environment of used) {
        const session = sharedSessions.get(environment);
        if (!session || session.closed || session.destroyed) continue;
        if (typeof session.unref === "function") {
          session.unref();
        } else {
          sharedSessions.delete(environment);
          session.close();
        }
      }
      used.clear();
    },
  };
}

/** How long one drain keeps taking batches. Then it ends and the next run goes on at once, well inside an action's time limit. */
const DRAIN_RUN_MS = 4 * 60_000;
/** Requests in flight at once. APNs allows far more streams on one connection. */
const MAX_IN_FLIGHT = 100;

/**
 * Sends every due push. It takes the due rows in batches (`pushQueue:claim_pushes`), sends a batch
 * over one HTTP/2 session per APNs host with many requests in flight, and records the batch in one
 * mutation (`pushQueue:record_pushes`). It keeps going until nothing is due, then schedules its
 * next run (`lib/pushDrain.ts`). A lone push goes out at once, with one connection of its own.
 */
export const drain_pushes = internalAction({
  args: {},
  handler: async (ctx) => {
    const config = readApnsConfig(process.env);
    if (config.missing.length > 0) {
      // Local backends have no APNs keys. The rows stay unsent, and nothing retries them.
      console.error("push delivery is not configured", { missing: config.missing });
      return null;
    }
    const transport = createTransport(config);
    const stopAt = Date.now() + DRAIN_RUN_MS;
    try {
      while (Date.now() < stopAt) {
        const due = await ctx.runQuery(internal.pushQueue.due_pushes, {});
        if (due.length === 0) break;
        const { claimed, unclaimed } = await claim(ctx, due);
        const sent = await inParallel(claimed, MAX_IN_FLIGHT, (push) => send(push, transport, config.bundleId));
        await record(ctx, [...sent, ...unclaimed]);
      }
    } finally {
      transport.close();
    }
    await ctx.runMutation(internal.pushQueue.drain_finished, {});
    return null;
  },
});

/**
 * Claims a batch in one mutation. When that fails, such as on a conflict with a busy writer, each
 * row gets its own, so one row that cannot be claimed holds up no other.
 */
async function claim(ctx: ActionCtx, due: QueuedPush[]): Promise<{ claimed: ClaimedPush[]; unclaimed: SendOutcome[] }> {
  try {
    return { claimed: await ctx.runMutation(internal.pushQueue.claim_pushes, { pushes: due }), unclaimed: [] };
  } catch (error) {
    console.error("push batch claim failed", { error: String(error) });
  }
  const claimed: ClaimedPush[] = [];
  const unclaimed: SendOutcome[] = [];
  for (const push of due) {
    try {
      claimed.push(...(await ctx.runMutation(internal.pushQueue.claim_pushes, { pushes: [push] })));
    } catch (error) {
      unclaimed.push({ ...push, status: "unclaimed", error: String(error) });
    }
  }
  return { claimed, unclaimed };
}

/** Records a batch in one mutation, or each row on its own when that fails, so a push that went out is not sent again. */
async function record(ctx: ActionCtx, outcomes: SendOutcome[]): Promise<void> {
  if (outcomes.length === 0) return;
  try {
    await ctx.runMutation(internal.pushQueue.record_pushes, { outcomes });
    return;
  } catch (error) {
    console.error("push batch record failed", { error: String(error) });
  }
  for (const outcome of outcomes) {
    try {
      await ctx.runMutation(internal.pushQueue.record_pushes, { outcomes: [outcome] });
    } catch (error) {
      // The row keeps its lease, and a drain takes it again once the lease ends.
      console.error("push record failed", { error: String(error) });
    }
  }
}

/** Runs `run` on every item, at most `limit` at once, and keeps the order. */
async function inParallel<T, R>(items: T[], limit: number, run: (item: T) => Promise<R>): Promise<R[]> {
  const results: R[] = [];
  let next = 0;
  const worker = async () => {
    while (next < items.length) {
      const index = next++;
      results[index] = await run(items[index]);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return results;
}

/** The APNs request of a claimed row, the device it goes to, and the host the row was queued for. */
function apnsRequest(claimed: ClaimedPush, bundleId: string) {
  switch (claimed.kind) {
    case "app":
      return {
        request: buildAppRequest(claimed.push, bundleId),
        deviceId: claimed.push.target_device_id,
        queuedEnvironment: claimed.push.apns_environment,
      };
    case "widget":
      return {
        request: buildWidgetRequest(claimed.push, bundleId),
        deviceId: claimed.push.target_widget_device_id,
        queuedEnvironment: claimed.push.apns_environment,
      };
    case "liveactivity":
      return {
        request: buildLiveActivityRequest(claimed.push, bundleId),
        deviceId: claimed.push.target_token_id,
        queuedEnvironment: claimed.push.apns_environment,
      };
  }
}

/** Sends one claimed row and says what APNs answered. A network error is a failed send, which is tried again. */
async function send(claimed: ClaimedPush, transport: ApnsTransport, bundleId: string): Promise<SendOutcome> {
  const { request, deviceId, queuedEnvironment } = apnsRequest(claimed, bundleId);
  const row = { kind: claimed.kind, outbox_id: claimed.push.outbox_id };
  let result: ApnsSendResult;
  try {
    result = await sendWithEnvironmentFallback(request, transport);
  } catch (error) {
    return { ...row, status: "failed", error: error instanceof Error ? error.message : String(error) };
  }
  if (result.ok) {
    return {
      ...row,
      status: "sent",
      device_id: deviceId,
      provider_message_id: result.providerMessageId,
      confirmed_environment: result.environment && result.environment !== queuedEnvironment ? result.environment : undefined,
    };
  }
  const error = result.error ?? "delivery failed";
  if (result.invalidToken || result.deviceRejected) {
    return { ...row, status: "refused", device_id: deviceId, error, token: result.invalidToken ? "dead" : "rejected" };
  }
  return { ...row, status: "failed", error };
}

/** Tells the call how many phones APNs accepted a ring for. A problem here never breaks the send. */
async function reportRingSent(ctx: ActionCtx, callId: string, reached: number): Promise<void> {
  try {
    await ctx.runMutation(internal.calls.ring_sent, { call_id: callId, reached });
  } catch (error) {
    console.error("call ring report failed", { error: String(error) });
  }
}

/**
 * Rings the callee's phones for a call that `calls:start_call` started: one PushKit push to each active
 * phone with a VoIP token, sent once. It has no outbox row and no retry, because a late ring is worse
 * than none, and APNs drops it at the ring deadline. A dead PushKit token is cleared from its device,
 * which keeps getting its other pushes.
 * Without APNs keys (a local backend) it logs and sends nothing, and the app rings from its subscription.
 */
export const send_call_ring = internalAction({
  args: { call_id: v.string() },
  handler: async (ctx, { call_id }) => {
    const config = readApnsConfig(process.env);
    if (config.missing.length > 0) {
      console.error("call ring delivery is not configured", { missing: config.missing });
      await reportRingSent(ctx, call_id, 0);
      return null;
    }
    const rings = await ctx.runQuery(internal.calls.prepare_call_ring, { call_id });
    if (rings.length === 0) {
      await reportRingSent(ctx, call_id, 0);
      return null;
    }
    let reached = 0;
    const transport = createTransport(config);
    const deadTokens: { device_id: string; voip_push_token: string }[] = [];
    try {
      await Promise.all(
        rings.map(async (ring) => {
          try {
            const result = await sendWithEnvironmentFallback(buildVoipRequest(ring, config.bundleId), transport);
            if (result.invalidToken) deadTokens.push({ device_id: ring.device_id, voip_push_token: ring.voip_push_token });
            else if (result.ok) reached += 1;
            else console.error("call ring failed", { error: result.error });
          } catch (error) {
            console.error("call ring failed", { error: String(error) });
          }
        }),
      );
    } finally {
      transport.close();
    }
    if (deadTokens.length > 0) {
      await ctx.runMutation(internal.pushQueue.clear_dead_voip_tokens, { devices: deadTokens });
    }
    await reportRingSent(ctx, call_id, reached);
    return null;
  },
});
