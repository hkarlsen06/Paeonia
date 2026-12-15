import { describe, expect, test } from "vitest";
import {
  apnsHeaders,
  buildAppApsPayload,
  buildAppRequest,
  buildProviderJwt,
  buildVoipRequest,
  buildWidgetApsPayload,
  buildWidgetRequest,
  cachedProviderTokens,
  isQuietNight,
  notificationThreadId,
  readApnsConfig,
  sendWithEnvironmentFallback,
  type ApnsHttpResponse,
  type ApnsSendRequest,
  type ApnsTransport,
  type PreparedNotification,
  type PreparedWidgetPush,
} from "./apns";

const alert: PreparedNotification = {
  outbox_id: "o1",
  target_device_id: "d1",
  push_token: "abc123",
  apns_environment: "sandbox",
  apns_push_type: "alert",
  apns_collapse_id: "daily:c1",
  title: "Alex",
  body: "Open Paeonia to see it.",
  payload: { type: "memory_created", route: "memories", deeplink: "paeonia://memories" },
  deliver_quietly: false,
  badge: null,
  lock_screen_detail_level: "private",
};

describe("quiet night", () => {
  test("night runs from 22:00 up to 07:00 on the local clock", () => {
    expect(isQuietNight("2026-10-20T19:59:00Z", "Europe/Oslo")).toBe(false);
    expect(isQuietNight("2026-10-20T20:00:00Z", "Europe/Oslo")).toBe(true);
    expect(isQuietNight("2026-10-20T23:30:00Z", "Europe/Oslo")).toBe(true);
    expect(isQuietNight("2026-10-21T04:59:00Z", "Europe/Oslo")).toBe(true);
    expect(isQuietNight("2026-10-21T05:00:00Z", "Europe/Oslo")).toBe(false);
  });

  test("a zone ahead of UTC is in its night while UTC is in the afternoon", () => {
    // Tokyo is UTC+9 all year.
    expect(isQuietNight("2026-10-20T12:59:00Z", "Asia/Tokyo")).toBe(false);
    expect(isQuietNight("2026-10-20T13:00:00Z", "Asia/Tokyo")).toBe(true);
    expect(isQuietNight("2026-10-20T21:59:00Z", "Asia/Tokyo")).toBe(true);
    expect(isQuietNight("2026-10-20T22:00:00Z", "Asia/Tokyo")).toBe(false);
  });

  test("a zone behind UTC is in its night while UTC is in the morning", () => {
    // Los Angeles is UTC-7 in October, so 05:30Z is 22:30 the evening before.
    expect(isQuietNight("2026-10-20T04:59:00Z", "America/Los_Angeles")).toBe(false);
    expect(isQuietNight("2026-10-20T05:30:00Z", "America/Los_Angeles")).toBe(true);
    expect(isQuietNight("2026-10-20T13:59:00Z", "America/Los_Angeles")).toBe(true);
    expect(isQuietNight("2026-10-20T14:00:00Z", "America/Los_Angeles")).toBe(false);
  });

  test("night ends at 07:00 local time on a daylight saving day", () => {
    // Oslo moves from UTC+1 to UTC+2 at 02:00 on 2026-03-29, so 07:00 comes an hour earlier in UTC.
    expect(isQuietNight("2026-03-28T05:59:00Z", "Europe/Oslo")).toBe(true);
    expect(isQuietNight("2026-03-28T06:00:00Z", "Europe/Oslo")).toBe(false);
    expect(isQuietNight("2026-03-29T04:59:00Z", "Europe/Oslo")).toBe(true);
    expect(isQuietNight("2026-03-29T05:00:00Z", "Europe/Oslo")).toBe(false);
    // Back to UTC+1 on 2026-10-25, so 22:00 that evening is 21:00Z.
    expect(isQuietNight("2026-10-25T20:59:00Z", "Europe/Oslo")).toBe(false);
    expect(isQuietNight("2026-10-25T21:00:00Z", "Europe/Oslo")).toBe(true);
  });
});

describe("payload builders", () => {
  test("alert payload carries the stored copy and the redacted payload, nothing else", () => {
    expect(buildAppApsPayload(alert)).toEqual({
      aps: {
        alert: { body: "Open Paeonia to see it.", title: "Alex" },
        sound: "default",
        "content-available": 1,
        "thread-id": "memories",
        category: "partner",
      },
      type: "memory_created",
      route: "memories",
      deeplink: "paeonia://memories",
      sender_name: "Alex",
      notification_id: "o1",
      notification_expires_at: undefined,
    });
  });

  test("only communication alert kinds carry mutable-content for the notification service extension", () => {
    for (const type of ["thread_message_sent", "widget_updated"]) {
      expect(buildAppApsPayload({ ...alert, payload: { type } }).aps).toMatchObject({ "mutable-content": 1 });
    }
    expect(buildAppApsPayload(alert).aps).not.toHaveProperty("mutable-content");
  });

  test("a quiet alert is passive and has no sound", () => {
    expect(buildAppApsPayload({ ...alert, deliver_quietly: true }).aps).toEqual({
      alert: { body: "Open Paeonia to see it.", title: "Alex" },
      "interruption-level": "passive",
      "content-available": 1,
      "thread-id": "memories",
      category: "partner",
    });
  });

  test("an ask to talk is time-sensitive, and goes passive like any alert when it lands quietly", () => {
    const talk = { ...alert, payload: { type: "talk_asked", thread_id: "t1", expires_at: "2026-11-22T14:00:00.000Z" } };
    expect(buildAppApsPayload(talk).aps).toMatchObject({ sound: "default", "interruption-level": "time-sensitive", category: "talk" });
    const quiet = buildAppApsPayload({ ...talk, deliver_quietly: true }).aps as Record<string, unknown>;
    expect(quiet["interruption-level"]).toBe("passive");
    expect(quiet.sound).toBeUndefined();
    expect(buildAppRequest(talk, "no.paeonia.app").expiration).toBe(String(Date.parse("2026-11-22T14:00:00.000Z") / 1000));
  });

  test("a recipient who chose descriptive gets the detail twin of the category, with the same copy", () => {
    const descriptive = buildAppApsPayload({ ...alert, lock_screen_detail_level: "descriptive" });
    expect(descriptive.aps).toMatchObject({
      alert: { body: "Open Paeonia to see it.", title: "Alex" },
      category: "partner.detail",
      "thread-id": "memories",
    });
    expect(buildAppApsPayload(alert).aps).toMatchObject({ category: "partner" });
  });

  test("an alert carries the badge number it was given, and leaves the icon alone without one", () => {
    expect(buildAppApsPayload({ ...alert, badge: 3 }).aps).toMatchObject({ badge: 3 });
    expect(buildAppApsPayload(alert).aps).not.toHaveProperty("badge");
  });

  test("a badge-only push sets the number, zero too, shows nothing, goes at low priority, and never stores at APNs", () => {
    const badgeOnly = { ...alert, title: null, body: null, payload: { type: "badge_update" }, badge: 0 };
    expect(buildAppApsPayload(badgeOnly)).toEqual({ aps: { badge: 0, "content-available": 1 }, type: "badge_update" });
    expect(buildAppRequest(badgeOnly, "no.paeonia.app")).toMatchObject({
      pushType: "alert",
      priority: "5",
      expiration: "0",
    });
  });

  test("an alert without a title leaves the title out and sends no sender name", () => {
    const payload = buildAppApsPayload({ ...alert, title: null });
    expect(payload.aps).toMatchObject({ alert: { body: "Open Paeonia to see it." } });
    expect((payload.aps as { alert: object }).alert).not.toHaveProperty("title");
    expect(JSON.parse(JSON.stringify(payload))).not.toHaveProperty("sender_name");
  });

  test("an alert without a body shows its title alone, with no empty body line", () => {
    const payload = buildAppApsPayload({ ...alert, body: null });
    expect((payload.aps as { alert: object }).alert).toEqual({ title: "Alex" });
  });

  test("each alert kind stacks by feature: a chat by its thread, a game by its kind", () => {
    const aps = (payload: Record<string, unknown>) =>
      buildAppApsPayload({ ...alert, payload }).aps as Record<string, unknown>;
    expect(aps({ type: "thread_message_sent", thread_id: "t1" })).toMatchObject({
      "thread-id": "chat:t1",
      category: "message",
    });
    expect(aps({ type: "missed_call", thread_id: "t1" })).toMatchObject({ "thread-id": "chat:t1", category: "call" });
    expect(aps({ type: "game_turn_ready", game_kind: "ludo" })).toMatchObject({ "thread-id": "game:ludo", category: "game" });
    expect(aps({ type: "game_result", game_kind: "ludo" })).toMatchObject({ "thread-id": "game:ludo", category: "game" });
    expect(aps({ type: "widget_updated" })).toMatchObject({ "thread-id": "widget", category: "drawing" });
    expect(aps({ type: "partner_answered" })).toMatchObject({ "thread-id": "daily", category: "answer" });
    expect(aps({ type: "question_time_reminder" })).toMatchObject({ "thread-id": "daily", category: "reminder" });
    expect(aps({ type: "streak_reminder" })).toMatchObject({ "thread-id": "streak", category: "reminder" });
    expect(aps({ type: "subscription_trial_reminder" })).toMatchObject({
      "thread-id": "subscription",
      category: "reminder",
    });
    expect(aps({ type: "reaction_added" })).toMatchObject({ "thread-id": "reactions", category: "partner" });
    expect(aps({ type: "date_reminder" })).toMatchObject({ "thread-id": "dates", category: "reminder" });
    expect(aps({ type: "data_export_ready" })).toMatchObject({ category: "account" });
  });

  test("every alert kind that has a category also has a detail twin for a descriptive recipient", () => {
    const descriptive = (type: string) =>
      buildAppApsPayload({ ...alert, lock_screen_detail_level: "descriptive", payload: { type } }).aps as Record<
        string,
        unknown
      >;
    expect(descriptive("reaction_added").category).toBe("partner.detail");
    expect(descriptive("date_reminder").category).toBe("reminder.detail");
    expect(descriptive("data_export_ready").category).toBe("account.detail");
  });

  test("an unknown kind gets no stack and no category, and a background push gets neither", () => {
    expect(notificationThreadId({ type: "something_new" })).toBeNull();
    expect(notificationThreadId({ type: "toString" })).toBeNull();
    const unknown = buildAppApsPayload({ ...alert, payload: { type: "toString" } }).aps as object;
    expect(unknown).not.toHaveProperty("thread-id");
    expect(unknown).not.toHaveProperty("category");
    const background = buildAppApsPayload({
      ...alert,
      apns_push_type: "background",
      payload: { type: "thread_message_sent", thread_id: "t1" },
    });
    expect(background.aps).toEqual({ "content-available": 1 });
  });

  test("background payload wakes the app without any visible text", () => {
    const payload = buildAppApsPayload({ ...alert, apns_push_type: "background", title: null, body: null });
    expect(payload).toEqual({
      aps: { "content-available": 1 },
      type: "memory_created",
      route: "memories",
      deeplink: "paeonia://memories",
    });
  });

  test("widget payload is a content-changed push", () => {
    const widget: PreparedWidgetPush = {
      outbox_id: "w1",
      target_widget_device_id: "wd",
      widget_push_token: "wtok",
      apns_environment: "production",
      apns_collapse_id: null,
      payload: { type: "widget_updated" },
    };
    expect(buildWidgetApsPayload(widget)).toEqual({ aps: { "content-changed": true }, type: "widget_updated" });
  });
});

describe("request builders", () => {
  test("app alert request", () => {
    const request = buildAppRequest(alert, "no.paeonia.app");
    expect(request).toMatchObject({
      token: "abc123",
      preferredEnvironment: "sandbox",
      topic: "no.paeonia.app",
      pushType: "alert",
      priority: "10",
      collapseId: "daily:c1",
    });
    expect(JSON.parse(request.body).aps.alert.title).toBe("Alex");
  });

  test("a reminder expires at its deadline, other alerts keep the APNs default", () => {
    expect(buildAppRequest(alert, "no.paeonia.app").expiration).toBeUndefined();
    const reminder = {
      ...alert,
      payload: { type: "streak_reminder", next_activity_deadline_at: "2026-10-11T22:00:00.000Z" },
    };
    expect(buildAppRequest(reminder, "no.paeonia.app").expiration).toBe(String(Date.parse("2026-10-11T22:00:00Z") / 1000));
    const invite = { ...alert, payload: { type: "game_invite", invite_sent_at: "2026-10-10T12:00:00.000Z" } };
    expect(buildAppRequest(invite, "no.paeonia.app").expiration).toBe(String(Date.parse("2026-10-10T12:15:00Z") / 1000));
    const story = { ...alert, payload: { type: "story_posted", expires_at: "2026-10-11T12:00:00.000Z" } };
    expect(buildAppRequest(story, "no.paeonia.app").expiration).toBe(String(Date.parse("2026-10-11T12:00:00Z") / 1000));
    const trial = { ...alert, payload: { type: "subscription_trial_reminder", trial_ends_at: "not a date" } };
    expect(buildAppRequest(trial, "no.paeonia.app").expiration).toBeUndefined();
  });

  test("background requests use priority 5 and expiration 0 so they never overwrite a queued alert", () => {
    expect(buildAppRequest({ ...alert, apns_push_type: "background" }, "no.paeonia.app")).toMatchObject({
      pushType: "background",
      priority: "5",
      expiration: "0",
    });
    const batteryWake: PreparedNotification = {
      ...alert,
      apns_push_type: "background",
      title: null,
      body: null,
      payload: { type: "battery_wake", couple_id: "c1", expires_at: "2026-10-10T12:10:00.000Z" },
    };
    expect(buildAppRequest(batteryWake, "no.paeonia.app")).toMatchObject({
      pushType: "background",
      priority: "5",
      expiration: "0",
    });
    expect(apnsHeaders("jwt", buildAppRequest(batteryWake, "no.paeonia.app"))).toMatchObject({
      "apns-push-type": "background",
      "apns-priority": "5",
      "apns-expiration": "0",
    });
  });

  test("a call ring is a PushKit push on the voip topic that APNs drops at the ring deadline", () => {
    const ring = {
      device_id: "d1",
      voip_push_token: "voiptok",
      apns_environment: "production" as const,
      call_id: "c1",
      caller_user_id: "u1",
      caller_name: "Bunny",
      ring_expires_at: "2026-10-10T12:00:45.000Z",
      is_video: true,
    };
    const request = buildVoipRequest(ring, "no.paeonia.app");
    expect(request).toMatchObject({
      token: "voiptok",
      preferredEnvironment: "production",
      topic: "no.paeonia.app.voip",
      pushType: "voip",
      priority: "10",
      expiration: String(Date.parse("2026-10-10T12:00:45Z") / 1000),
      collapseId: null,
    });
    // Ids, the deadline, the kind of call and the callee's own name for the caller.
    expect(JSON.parse(request.body)).toEqual({
      type: "call",
      call_id: "c1",
      caller_user_id: "u1",
      caller_name: "Bunny",
      ring_expires_at: "2026-10-10T12:00:45.000Z",
      video: true,
    });
    expect(apnsHeaders("jwt", request)).toMatchObject({
      "apns-topic": "no.paeonia.app.voip",
      "apns-push-type": "voip",
      "apns-priority": "10",
      "apns-expiration": String(Date.parse("2026-10-10T12:00:45Z") / 1000),
    });
  });

  test("widget request uses the widgets topic and push type, priority 10, expiration 0", () => {
    const request = buildWidgetRequest(
      {
        outbox_id: "w1",
        target_widget_device_id: "wd",
        widget_push_token: "wtok",
        apns_environment: "production",
        apns_collapse_id: "widget:1",
        payload: {},
      },
      "no.paeonia.app",
    );
    expect(request).toMatchObject({
      token: "wtok",
      topic: "no.paeonia.app.push-type.widgets",
      pushType: "widgets",
      priority: "10",
      expiration: "0",
      collapseId: "widget:1",
      body: '{"aps":{"content-changed":true}}',
    });
  });

  test("headers include the optional fields only when set", () => {
    const base: ApnsSendRequest = {
      token: "tok",
      preferredEnvironment: "production",
      topic: "t",
      pushType: "alert",
      body: "{}",
    };
    expect(apnsHeaders("jwt", base)).toEqual({
      ":method": "POST",
      ":path": "/3/device/tok",
      authorization: "bearer jwt",
      "apns-topic": "t",
      "apns-push-type": "alert",
      "content-type": "application/json",
    });
    expect(apnsHeaders("jwt", { ...base, priority: "5", expiration: "0", collapseId: "c" })).toMatchObject({
      "apns-priority": "5",
      "apns-expiration": "0",
      "apns-collapse-id": "c",
    });
  });
});

describe("sendWithEnvironmentFallback", () => {
  const request = buildAppRequest(alert, "no.paeonia.app");

  function transport(responses: (ApnsHttpResponse | Error)[], tokenError?: (env: string) => boolean) {
    const log: string[] = [];
    const stub: ApnsTransport = {
      async providerToken(environment) {
        if (tokenError?.(environment)) throw new Error("bad key");
        return `jwt-${environment}`;
      },
      async post(environment, jwt) {
        log.push(`${environment}:${jwt}`);
        const next = responses.shift()!;
        if (next instanceof Error) throw next;
        return next;
      },
    };
    return { stub, log };
  }

  test("success on the preferred host", async () => {
    const { stub, log } = transport([{ status: 200, apnsId: "id-1" }]);
    expect(await sendWithEnvironmentFallback(request, stub)).toEqual({ ok: true, providerMessageId: "id-1", environment: "sandbox" });
    expect(log).toEqual(["sandbox:jwt-sandbox"]);
  });

  test("BadDeviceToken tries the other host and reports the one that worked", async () => {
    const { stub, log } = transport([{ status: 400, reason: "BadDeviceToken" }, { status: 200, apnsId: "id-2" }]);
    expect(await sendWithEnvironmentFallback(request, stub)).toMatchObject({ ok: true, environment: "production" });
    expect(log).toEqual(["sandbox:jwt-sandbox", "production:jwt-production"]);
  });

  test("BadDeviceToken on both hosts and 410 mark the token invalid", async () => {
    const both = transport([{ status: 400, reason: "BadDeviceToken" }, { status: 400, reason: "BadDeviceToken" }]);
    expect(await sendWithEnvironmentFallback(request, both.stub)).toEqual({
      ok: false,
      error: "BadDeviceToken",
      invalidToken: true,
      environment: "production",
    });
    const gone = transport([{ status: 410, reason: "Unregistered" }]);
    expect(await sendWithEnvironmentFallback(request, gone.stub)).toMatchObject({ ok: false, error: "Unregistered", invalidToken: true });
    expect(gone.log).toHaveLength(1);
  });

  test("a token of another app is refused for itself, on its host only", async () => {
    const { stub, log } = transport([{ status: 400, reason: "DeviceTokenNotForTopic" }]);
    expect(await sendWithEnvironmentFallback(request, stub)).toEqual({
      ok: false,
      error: "DeviceTokenNotForTopic",
      deviceRejected: true,
      environment: "sandbox",
    });
    expect(log).toHaveLength(1);
  });

  test("other failures are not retried on the other host and are not invalid tokens", async () => {
    const { stub, log } = transport([{ status: 429, reason: "TooManyRequests" }]);
    const result = await sendWithEnvironmentFallback(request, stub);
    expect(result).toEqual({ ok: false, error: "TooManyRequests", environment: "sandbox" });
    expect(log).toHaveLength(1);
    const noReason = transport([{ status: 503 }]);
    expect(await sendWithEnvironmentFallback(request, noReason.stub)).toMatchObject({ error: "status 503" });
  });

  test("a provider token failure falls through to the next host", async () => {
    const { stub, log } = transport([{ status: 200, apnsId: "id-3" }], (env) => env === "sandbox");
    expect(await sendWithEnvironmentFallback(request, stub)).toMatchObject({ ok: true, environment: "production" });
    expect(log).toEqual(["production:jwt-production"]);
    const none = transport([], () => true);
    expect(await sendWithEnvironmentFallback(request, none.stub)).toEqual({ ok: false, error: "provider token unavailable" });
  });

  test("a network error propagates to the caller", async () => {
    const { stub } = transport([new Error("socket hang up")]);
    await expect(sendWithEnvironmentFallback(request, stub)).rejects.toThrow("socket hang up");
  });
});

describe("provider token", () => {
  async function pem() {
    const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
    const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
    let binary = "";
    for (const byte of der) binary += String.fromCharCode(byte);
    const body = btoa(binary).replace(/(.{64})/g, "$1\n");
    return { pem: `-----BEGIN PRIVATE KEY-----\n${body}\n-----END PRIVATE KEY-----`, publicKey: pair.publicKey };
  }

  const decode = (part: string) => Uint8Array.from(atob(part.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));

  test("is an ES256 JWT that verifies with the public key", async () => {
    const { pem: privateKey, publicKey } = await pem();
    const jwt = await buildProviderJwt({ keyId: "KEY1234567", teamId: "TEAM123456", privateKey }, 1_790_000_000);
    const [header, claims, signature] = jwt.split(".");
    expect(JSON.parse(new TextDecoder().decode(decode(header)))).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(JSON.parse(new TextDecoder().decode(decode(claims)))).toEqual({ iss: "TEAM123456", iat: 1_790_000_000 });
    expect(decode(signature)).toHaveLength(64);
    const valid = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      publicKey,
      decode(signature),
      new TextEncoder().encode(`${header}.${claims}`),
    );
    expect(valid).toBe(true);
  });

  test("accepts a key with escaped newlines, like an environment variable", async () => {
    const { pem: privateKey } = await pem();
    const jwt = await buildProviderJwt({ keyId: "K", teamId: "T", privateKey: privateKey.replace(/\n/g, "\\n") }, 1);
    expect(jwt.split(".")).toHaveLength(3);
  });

  test("is cached per environment until it is 40 minutes old", async () => {
    const { pem: privateKey } = await pem();
    let seconds = 1_000;
    const credentials = { keyId: "K", teamId: "T", privateKey };
    const tokens = cachedProviderTokens(() => credentials, () => seconds);
    const first = await tokens("sandbox");
    seconds += 2399;
    expect(await tokens("sandbox")).toBe(first);
    seconds += 1;
    expect(await tokens("sandbox")).not.toBe(first);
  });
});

describe("readApnsConfig", () => {
  test("lists missing settings and falls back to production credentials for sandbox", () => {
    expect(readApnsConfig({}).missing).toEqual(["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_PRIVATE_KEY"]);
    expect(readApnsConfig({}).bundleId).toBe("no.paeonia.app");
    const config = readApnsConfig({ APNS_KEY_ID: "K", APNS_TEAM_ID: "T", APNS_PRIVATE_KEY: "P", APNS_BUNDLE_ID: "x.y" });
    expect(config.missing).toEqual([]);
    expect(config.sandbox).toEqual({ keyId: "K", teamId: "T", privateKey: "P" });
    expect(config.bundleId).toBe("x.y");
    const split = readApnsConfig({
      APNS_KEY_ID: "K",
      APNS_TEAM_ID: "T",
      APNS_PRIVATE_KEY: "P",
      APNS_SANDBOX_KEY_ID: "SK",
      APNS_SANDBOX_PRIVATE_KEY: "SP",
    });
    expect(split.sandbox).toEqual({ keyId: "SK", teamId: "T", privateKey: "SP" });
    expect(split.production.keyId).toBe("K");
  });
});
