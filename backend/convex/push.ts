"use node";

// APNs delivery. Node, because APNs only speaks HTTP/2. The send-time checks and
// result recording are in pushQueue.ts, the pure request builders in lib/apns.ts.

import { v } from "convex/values";
import { connect, type ClientHttp2Session } from "node:http2";
import { internal } from "./_generated/api";
import { internalAction, type ActionCtx } from "./_generated/server";
import type { PushOutcome } from "./pushQueue";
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

/** One HTTP/2 session per host for one send. */
function createTransport(config: ApnsConfig): ApnsTransport & { close(): void } {
  const sessions = new Map<ApnsEnvironment, ClientHttp2Session>();

  const sessionFor = (environment: ApnsEnvironment): ClientHttp2Session => {
    const existing = sessions.get(environment);
    if (existing && !existing.closed && !existing.destroyed) return existing;
    const session = connect(`https://${apnsHost(environment)}`);
    // An idle session error must not crash the action. The next request opens a new session.
    session.on("error", () => sessions.delete(environment));
    session.on("close", () => sessions.delete(environment));
    sessions.set(environment, session);
    return session;
  };

  return {
    providerToken: sharedProviderTokens(config),
    post(environment, jwt, request: ApnsSendRequest) {
      return new Promise<ApnsHttpResponse>((resolve, reject) => {
        const session = sessionFor(environment);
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
      for (const session of sessions.values()) session.close();
      sessions.clear();
    },
  };
}

/**
 * Sends one outbox row. Each call is one pushWorkpool work item. A network error or any APNs
 * failure other than a refused token throws, so the pool retries it with backoff, and `push_finished`
 * fails the row once the retries run out. A refused token is not retried: `push_finished` fails the
 * row and retires the device, at once for a dead token and after a few in a row for one APNs
 * refuses for another reason.
 *
 * Each send opens its own HTTP/2 session. A Convex action cannot keep a session open between runs,
 * and at this app's volume one TLS handshake per push is fine. The provider token is shared.
 */
export const send_push = internalAction({
  args: { kind: v.union(v.literal("app"), v.literal("widget"), v.literal("liveactivity")), outbox_id: v.string() },
  handler: async (ctx, { kind, outbox_id }): Promise<PushOutcome | null> => {
    const config = readApnsConfig(process.env);
    if (config.missing.length > 0) {
      // Local backends have no APNs keys. The row stays unsent, and nothing retries it.
      console.error("push delivery is not configured", { missing: config.missing });
      return null;
    }

    let request: ApnsSendRequest;
    let deviceId: string;
    let queuedEnvironment: ApnsEnvironment;
    if (kind === "app") {
      const notification = await ctx.runMutation(internal.pushQueue.prepare_notification, { outbox_id });
      if (!notification) return null;
      request = buildAppRequest(notification, config.bundleId);
      deviceId = notification.target_device_id;
      queuedEnvironment = notification.apns_environment;
    } else if (kind === "liveactivity") {
      const push = await ctx.runMutation(internal.pushQueue.prepare_live_activity_push, { outbox_id });
      if (!push) return null;
      request = buildLiveActivityRequest(push, config.bundleId);
      deviceId = push.target_token_id;
      queuedEnvironment = push.apns_environment;
    } else {
      const push = await ctx.runMutation(internal.pushQueue.prepare_widget_push, { outbox_id });
      if (!push) return null;
      request = buildWidgetRequest(push, config.bundleId);
      deviceId = push.target_widget_device_id;
      queuedEnvironment = push.apns_environment;
    }

    const transport = createTransport(config);
    let result: ApnsSendResult;
    try {
      result = await sendWithEnvironmentFallback(request, transport);
    } finally {
      transport.close();
    }

    if (!result.ok && !result.invalidToken && !result.deviceRejected) {
      throw new Error(result.error ?? "delivery failed");
    }
    // APNs answered for good. `push_finished` records this in one mutation, and nothing here
    // throws after the send, so the pool never retries a push that already went out.
    return {
      device_id: deviceId,
      provider_message_id: result.providerMessageId,
      error: result.ok ? undefined : (result.error ?? "delivery failed"),
      invalid_token: Boolean(result.invalidToken),
      device_rejected: Boolean(result.deviceRejected),
      confirmed_environment:
        result.ok && result.environment && result.environment !== queuedEnvironment ? result.environment : undefined,
    };
  },
});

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
