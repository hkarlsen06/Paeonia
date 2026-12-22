import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { buildAppRequest, buildLiveActivityRequest, buildVoipRequest, buildWidgetRequest, sendWithEnvironmentFallback } from "./lib/apns";
import { newUuid } from "./lib/ids";
import { enqueueNotificationForUser, enqueueWidgetUpdateAlert, insertWidgetPushOutbox } from "./lib/notifications";
import { nowIso } from "./lib/time";
import { prepareLiveActivityPush, prepareNotification, prepareWidgetPush } from "./pushQueue";
import { addDevice } from "./test.setup";

const marker = "private-marker-822ffa";
const bundle = "no.paeonia.app";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-10T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

async function setup() {
  const pair = await encryptedPair();
  const { t, bob, coupleId } = pair;
  const phone = await addDevice(t, bob.userId, { locale: "en" });
  await t.run(async (ctx) => {
    const member = await ctx.db.query("couple_members")
      .withIndex("by_couple_id_user_id", q => q.eq("couple_id", coupleId).eq("user_id", bob.userId)).unique();
    await ctx.db.patch(member!._id, { partner_nickname: marker, birthday: "2000-11-02" });
    await ctx.db.patch(phone._id, { voip_push_token: "fa".repeat(32) });
  });
  return { ...pair, phone };
}

describe("encrypted notifications", () => {
  test("a drawing and a chat keep their routes but carry no identity, avatar request or stale copy", async () => {
    const { t, alice, bob, coupleId } = await setup();
    const thread = newUuid();
    await t.run(async (ctx) => {
      await enqueueWidgetUpdateAlert(ctx, {
        couple_id: coupleId, author_user_id: alice.userId, canvas_id: newUuid(), revision_id: newUuid(),
      });
      await enqueueNotificationForUser(ctx, {
        recipient_user_id: bob.userId,
        kind: "thread_message_sent",
        payload: {
          type: "thread_message_sent", actor_user_id: alice.userId, couple_id: coupleId,
          thread_id: thread, route: "chat", deeplink: "paeonia://chat",
        },
      });
    });
    const rows = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(rows).toHaveLength(2);
    expect(JSON.stringify(rows)).not.toContain(marker);
    for (const row of rows) {
      await t.run((ctx) => ctx.db.patch(row._id, {
        title: marker, body: marker, redaction_level: "private", apns_collapse_id: marker,
      }));
      const prepared = await t.run((ctx) => prepareNotification(ctx, row.id));
      expect(prepared).not.toBeNull();
      const request = buildAppRequest(prepared!, bundle);
      expect(JSON.stringify(request)).not.toContain(marker);
      const delivered = JSON.parse(request.body);
      expect(delivered.aps.alert.title).toBe("Your partner");
      expect(delivered.aps.alert.body).toBeTruthy();
      expect(delivered).not.toHaveProperty("sender_name");
      expect(delivered.aps).not.toHaveProperty("mutable-content");
      expect(delivered.deeplink).toBe(row.kind === "widget_updated" ? "paeonia://widget/drawing" : "paeonia://chat");
    }
    expect(JSON.stringify(await t.run((ctx) => ctx.db.query("notification_outbox").collect()))).not.toContain(marker);
  });

  test("a private reaction never enters the outbox or a retry, even as ciphertext, and a payload that carries it is refused", async () => {
    const { t, alice, bob, coupleId } = await setup();
    const target = newUuid();
    const emoji = await alice.seal("reaction", target, newUuid(), marker);
    await t.run(async (ctx) => {
      await ctx.db.insert("reactions", {
        couple_id: coupleId, target_kind: "story", target_id: target, user_id: alice.userId, emoji,
        created_at: nowIso(), updated_at: nowIso(),
      });
    });
    const payload = {
      type: "reaction_added", actor_user_id: alice.userId, couple_id: coupleId,
      target_kind: "story", target_id: target, route: "us", deeplink: `paeonia://stories/story?storyId=${target}`,
    };
    await expect(t.run((ctx) => enqueueNotificationForUser(ctx, {
      recipient_user_id: bob.userId, kind: "reaction_added", payload: { ...payload, emoji },
    }))).rejects.toThrow("notification payload contains sensitive or unsupported fields");
    expect(await t.run((ctx) => ctx.db.query("notification_outbox").collect())).toEqual([]);
    await t.run((ctx) => enqueueNotificationForUser(ctx, { recipient_user_id: bob.userId, kind: "reaction_added", payload }));
    const row = await t.run((ctx) => ctx.db.query("notification_outbox").unique());
    expect(row).not.toBeNull();
    expect(JSON.stringify(row)).not.toContain(emoji);
    const push = await t.run((ctx) => prepareNotification(ctx, row!.id));
    const sent = JSON.parse(buildAppRequest(push!, bundle).body);
    expect(sent.aps.alert).toEqual({ title: "Your partner reacted to your story" });
    // The app clears the alert by these once the person has seen the reaction.
    expect(sent).toMatchObject({ target_kind: "story", target_id: target });
    expect(sent).not.toHaveProperty("emoji");
    expect(JSON.stringify(sent)).not.toContain(marker);
    // A row that was given the emoji afterwards is dropped at the send, not delivered with it.
    await t.run((ctx) => ctx.db.patch(row!._id, { payload: { ...row!.payload, emoji: marker } }));
    expect(await t.run((ctx) => prepareNotification(ctx, row!.id))).toBeNull();
    expect(await t.run((ctx) => ctx.db.query("notification_outbox").unique())).toMatchObject({
      last_error: "notification payload contains sensitive or unsupported fields",
    });
  });

  test("the partner's name is off until the person asks for it, and then the push only asks the phone to add it", async () => {
    const { t, alice, bob, coupleId } = await setup();
    const send = async (kind: "partner_joined" | "question_time_reminder") => {
      await t.run((ctx) => enqueueNotificationForUser(ctx, {
        recipient_user_id: bob.userId, kind,
        payload: kind === "partner_joined"
          ? { type: kind, actor_user_id: alice.userId, couple_id: coupleId }
          : { type: kind, couple_id: coupleId, partner_answered: true },
      }));
      const row = (await t.run((ctx) => ctx.db.query("notification_outbox").order("desc").first()))!;
      return JSON.parse(buildAppRequest((await t.run((ctx) => prepareNotification(ctx, row.id)))!, bundle).body);
    };
    const enable = (p_enabled: boolean) =>
      bob.as.mutation(api.identity.set_notification_preference, { p_column: "partner_name_enabled", p_enabled });

    const off = await send("partner_joined");
    expect(off).not.toHaveProperty("names_partner");
    expect(off.aps).not.toHaveProperty("mutable-content");
    expect(await enable(true)).toMatchObject({ partner_name_enabled: true });
    const on = await send("partner_joined");
    // The words stay the server's own. It holds no name to send.
    expect(on).toMatchObject({ names_partner: true, aps: { "mutable-content": 1, alert: { title: "Your partner joined you" } } });
    // Question time speaks in Paeonia's own voice.
    await bob.as.mutation(api.identity.set_question_time_reminder, { p_enabled: true, p_minutes: 1200 });
    const question = await send("question_time_reminder");
    expect(question).toMatchObject({ type: "question_time_reminder", aps: { alert: { body: "Answer to see what your partner said." } } });
    expect(question).not.toHaveProperty("names_partner");
    await enable(false);
    expect(await send("partner_joined")).not.toHaveProperty("names_partner");
  });

  test("a stale device registration cannot deliver an old couple's notification to another account", async () => {
    const { t, alice, bob, coupleId, phone } = await setup();
    await t.run((ctx) => enqueueNotificationForUser(ctx, {
      recipient_user_id: bob.userId, kind: "partner_joined",
      payload: { type: "partner_joined", actor_user_id: alice.userId, couple_id: coupleId },
    }));
    const row = await t.run((ctx) => ctx.db.query("notification_outbox").unique());
    await t.run((ctx) => ctx.db.patch(phone._id, { user_id: alice.userId }));
    expect(await t.run((ctx) => prepareNotification(ctx, row!.id))).toBeNull();
  });

  test("a lock screen without the archive receives progress but no profile, personal dates or location", async () => {
    const { bob, coupleId } = await setup();
    const state = await bob.as.query(api.widget.get_lock_screen_state, { p_now: nowIso() });
    expect(state?.couple_id).toBe(coupleId);
    expect(state?.streak).toBeDefined();
    expect(state?.dates).toEqual({ countdowns: [], birthdays: [], visits: [] });
    expect(state?.started_on).toBeNull();
    expect(state?.distance).toBeNull();
    expect(JSON.stringify(state)).not.toContain(marker);
  });

  test("push-to-start attributes, watch alerts and VoIP rings never copy a private name", async () => {
    const { t, alice, bob } = await setup();
    await bob.as.mutation(api.liveActivities.register_live_activity_token, {
      p_apns_environment: "sandbox", p_locale: "en_US", p_install_id: newUuid(), p_kind: "start", p_token: "ab".repeat(32),
    });
    await alice.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    vi.advanceTimersByTime(1);
    await t.finishInProgressScheduledFunctions();
    const row = await t.run((ctx) => ctx.db.query("live_activity_push_outbox").unique());
    const push = await t.run((ctx) => prepareLiveActivityPush(ctx, row!.id));
    const activity = JSON.parse(buildLiveActivityRequest(push!, bundle).body);
    expect(activity.aps.attributes.partnerName).toBe("");
    expect(JSON.stringify(activity)).not.toContain(marker);
    const call = newUuid();
    await alice.as.mutation(api.calls.start_call, { p_call_id: call, p_device_id: alice.deviceId, p_video: false });
    const rings = await t.query(internal.calls.prepare_call_ring, { call_id: call });
    expect(rings).toHaveLength(1);
    const ring = JSON.parse(buildVoipRequest(rings[0], bundle).body);
    expect(ring.call_id).toBe(call);
    expect(ring.caller_name).toBeNull();
    expect(JSON.stringify(ring)).not.toContain(marker);
  });

  test("values cannot hide text under an approved payload key", async () => {
    const { t, bob, coupleId } = await setup();
    for (const extra of [
      { thread_id: marker }, { game_kind: marker }, { route: marker }, { deeplink: `paeonia://chat?${marker}` },
      { question_id: true }, { message_id: 834 },
    ]) {
      await expect(t.run((ctx) => enqueueNotificationForUser(ctx, {
        recipient_user_id: bob.userId, kind: "thread_message_sent",
        payload: { type: "thread_message_sent", couple_id: coupleId, ...extra },
      }))).rejects.toThrow(/unsupported fields/);
    }
    expect(await t.run(ctx => ctx.db.query("notification_outbox").collect())).toHaveLength(0);
  });

  test("widget wakeups remove stale metadata before the send and recheck ownership", async () => {
    const { t, alice, bob } = await setup();
    const id = newUuid();
    const timestamp = nowIso();
    const device = await t.run(async ctx => {
      const device = await ctx.db.insert("widget_push_devices", {
        id, user_id: bob.userId, widget_kind: "PaeoniaWidget", widget_push_token: "ca".repeat(32),
        widget_push_token_hash: "f".repeat(64), apns_environment: "sandbox", last_seen_at: timestamp,
        revision: 1, created_at: timestamp, updated_at: timestamp,
      });
      await insertWidgetPushOutbox(ctx, {
        recipient_user_id: bob.userId, target_widget_device_id: id, widget_push_token_hash: "f".repeat(64),
        apns_environment: "sandbox", payload: { type: "widget_updated", actor_user_id: marker },
        apns_collapse_id: marker,
      });
      return device;
    });
    const row = await t.run(ctx => ctx.db.query("widget_push_outbox").unique());
    expect(JSON.stringify(row)).not.toContain(marker);
    await t.run(ctx => ctx.db.patch(row!._id, {
      payload: { type: "widget_updated", actor_user_id: marker }, apns_collapse_id: marker,
    }));
    const prepared = await t.run(ctx => prepareWidgetPush(ctx, row!.id));
    expect(JSON.stringify(buildWidgetRequest(prepared!, bundle))).not.toContain(marker);
    await t.run(ctx => ctx.db.patch(device, { user_id: alice.userId }));
    expect(await t.run(ctx => prepareWidgetPush(ctx, row!.id))).toBeNull();
  });

  test("a transport or signing failure cannot turn its private message into an outbox error", async () => {
    const request = buildWidgetRequest({
      outbox_id: newUuid(), target_widget_device_id: newUuid(), widget_push_token: "ca".repeat(32),
      apns_environment: "sandbox", apns_collapse_id: null, payload: { type: "widget_updated" },
    }, bundle);
    const transport = {
      async providerToken() { return "token"; },
      async post() { return { status: 400, reason: marker }; },
    };
    const response = await sendWithEnvironmentFallback(request, transport);
    expect(response.error).toBe("delivery failed");
    const signing = await sendWithEnvironmentFallback(request, {
      ...transport, providerToken: async () => { throw new Error(marker); },
    });
    expect(signing.error).toBe("provider token unavailable");
  });
});
