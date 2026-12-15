import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { attachProtectedFile, type Member } from "./dailyEncryption.testHelpers";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { failure, op, setMediaEnv } from "./media.testing";

const now = "2026-11-10T12:00:00.000Z";
const first = "2026-11-11T12:00:00.000Z";
const second = "2026-11-12T12:00:00.000Z";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date(now));
});
afterEach(() => { vi.useRealTimers(); });

async function request(
  author: Member, id: string, delivery: "now" | "at" | "morning" | "together",
  options: { edit?: boolean; at?: string; asset?: string; body?: string } = {},
) {
  const operation = op();
  const revision = operation.p_client_operation_id;
  const intent = [id, options.edit ? "edit" : "send", delivery, options.at ? Date.parse(options.at) : "-", options.asset ?? "-"].join(":");
  return {
    ...operation, p_letter_id: id, p_delivery_kind: delivery,
    ...(options.at ? { p_deliver_at: options.at } : {}),
    ...(options.asset ? { p_media_asset_id: options.asset } : {}),
    p_template_key: await author.seal("letter_template", id, revision, "miss_you".padEnd(16), "g"),
    p_body: await author.seal("letter_body", id, revision, options.body ?? "letter test marker", "g"),
    p_delivery_proof: await author.seal("letter_delivery", intent, revision, "1", "g"),
  };
}

test("a scheduled letter rejects plaintext, swapped card, altered schedule, action, revision and revoked replays", async () => {
  const { t, alice, bob } = await encryptedPair();
  const id = newUuid();
  const args = await request(alice, id, "at", { at: first });
  const send = (changes: Partial<typeof args> = {}) => alice.as.mutation(api.letters.send_letter, { ...args, ...changes });
  expect((await failure(alice.as.mutation(api.letters.send_letter, {
    ...op(), p_letter_id: newUuid(), p_delivery_kind: "now", p_template_key: "birthday", p_body: "plaintext",
  }))).code).toBe("42501");
  const revision = args.p_client_operation_id;
  for (const change of [
    { p_body: "plaintext" }, { p_template_key: "blank" }, { p_delivery_kind: "now" as const },
    { p_body: args.p_body.slice(0, -6) + "aaaa==" }, { p_deliver_at: second },
    { p_client_operation_id: newUuid() }, { p_letter_id: newUuid() }, { p_delivery_proof: undefined },
    { p_template_key: await alice.seal("letter_template", id, revision, "birthday", "g") },
    { p_body: await bob.seal("letter_body", id, revision, "unauthorized", "g") },
    { p_body: await alice.seal("letter_body", id, revision, "wrong audience", "s") },
    { p_body: await alice.seal("letter_body", id, revision, "😀".repeat(2001), "g") },
  ]) {
    expect((await failure(send(change))).code).toBe("42501");
  }
  expect(await t.run((ctx) => ctx.db.query("letters").collect())).toEqual([]);
  expect((await failure(alice.as.mutation(api.letters.edit_letter, args))).code).toBe("42501");
  const sent = await send();
  expect(await send()).toEqual(sent);
  await t.run(async (ctx) => {
    await ctx.db.patch((await getByUuid(ctx, "encryption_devices", alice.deviceId))!._id, { revoked_at: nowIso() });
  });
  expect((await failure(send())).code).toBe("42501");
});

test("keeps protected bytes and image keys out of every recipient list, job and stale response until the edited delivery is opened", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob } = pair;
  const id = newUuid();
  const media = await attachProtectedFile(pair, id, "letter_image");
  const send = await request(alice, id, "at", { at: first, asset: media.id });
  const write = () => alice.as.mutation(api.letters.send_letter, send);
  const inbox = () => bob.as.query(api.letters.get_letters, {});
  const older = () => bob.as.query(api.letters.get_older_letters, {
    p_before_at: "2026-12-12T12:00:00.000Z", p_before_id: newUuid(), p_list: "received", p_limit: 25,
  });
  const open = () => bob.as.mutation(api.letters.open_letter, { p_letter_id: id });
  const image = () => bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: media.id });
  const deliver = () => t.mutation(internal.letters.deliver_letter, { letter_id: id });
  const before = await inbox();
  expect(await write()).toMatchObject({ body: send.p_body, template_key: send.p_template_key, state: "sealed" });
  const edit = await request(alice, id, "at", { edit: true, at: second, asset: media.id, body: "😀".repeat(2000) });
  const change = () => alice.as.mutation(api.letters.edit_letter, edit);
  const updated = await change();
  expect(await write()).toEqual(updated);
  vi.setSystemTime(new Date(first));
  await deliver();
  expect(await inbox()).toEqual(before);
  expect((await older()).letters).toEqual([]);
  expect((await failure(open())).code).toBe("42501");
  expect((await failure(image())).code).toBe("42501");
  vi.setSystemTime(new Date(second));
  await deliver();
  const waiting = await inbox();
  expect(waiting.waiting[0]).toMatchObject({ state: "delivered", body: null, template_key: null, media_asset_id: null, created_at: null });
  expect(JSON.stringify([waiting, await older()])).not.toContain("p1.");
  expect((await failure(image())).code).toBe("42501");
  expect(await open()).toMatchObject({
    body: edit.p_body, template_key: edit.p_template_key, state: "opened", content_revision: edit.p_client_operation_id,
  });
  expect((await older()).letters[0].body).toBe(edit.p_body);
  expect((await image())[0]).toMatchObject({ media: { encrypted_descriptor: media.descriptor } });
  const [letters, operations, outbox, jobs] = await t.run((ctx) => Promise.all([
    ctx.db.query("letters").collect(), ctx.db.query("client_operations").collect(),
    ctx.db.query("notification_outbox").collect(), ctx.db.system.query("_scheduled_functions").collect(),
  ]));
  expect(letters).toMatchObject([{ body: edit.p_body, sealed_template: edit.p_template_key }]);
  expect(letters[0].template_key).toBeUndefined();
  expect(JSON.stringify([letters, operations, outbox, jobs])).not.toMatch(/miss_you|letter test marker/);
  expect(JSON.stringify([operations, outbox, jobs])).not.toContain("p1.");
  await alice.as.mutation(api.letters.delete_letter, { ...op(), p_letter_id: id });
  expect(await write()).toBeNull();
  expect(await change()).toBeNull();
  expect(await inbox()).toEqual(before);
  expect((await failure(image())).code).toBe("42501");
  expect(JSON.stringify(await t.run((ctx) => ctx.db.query("letters").collect()))).not.toContain("p1.");
});

test("a meeting grant must postdate the letter and still withholds its content until open", async () => {
  const { alice, bob, t, coupleId } = await encryptedPair();
  for (const member of [alice, bob]) {
    const consent = {
      ...op(), p_couple_id: coupleId, p_is_enabled: true, p_consent_version: "location-sharing-v4", p_source: "settings_toggle",
    };
    const revision = await sha256Hex([
      consent.p_client_operation_id, consent.p_client_id, consent.p_client_sequence, Date.parse(consent.p_local_created_at),
      "-", "-", consent.p_source, consent.p_consent_version,
    ].join("\n"));
    await member.as.mutation(api.location.update_location_sharing_preference, {
      ...consent, p_approval: await member.seal("location_consent", member.userId, revision, ""),
    });
  }
  const id = newUuid();
  const args = await request(alice, id, "together");
  const sent = await alice.as.mutation(api.letters.send_letter, args);
  expect(sent).toMatchObject({ state: "sealed", deliver_at: null });
  const meeting = (at: string) => t.mutation(internal.letters.deliver_meeting_letters, {
    couple_id: coupleId, recipient_user_id: bob.userId, written_before: at,
  });
  const inbox = () => bob.as.query(api.letters.get_letters, {});
  await meeting("2026-11-09T23:59:59.000Z");
  expect((await inbox()).received.letters).toEqual([]);
  vi.setSystemTime(new Date(first));
  await meeting(first);
  const delivered = await inbox();
  expect(delivered.waiting).toHaveLength(1);
  expect(JSON.stringify(delivered)).not.toContain("p1.");
  expect(await bob.as.mutation(api.letters.open_letter, { p_letter_id: id })).toMatchObject({
    state: "opened", body: args.p_body, template_key: args.p_template_key,
  });
});
