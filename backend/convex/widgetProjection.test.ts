import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { acceptance, makePeriod, makeVault, paired, replacement } from "./encryptionTrust.testing";
import { getByUuid } from "./lib/db";
import { retireEpoch } from "./lib/encryptionTrust";
import { reopenCouple } from "./lib/relationshipRestore";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { endCouple, failure, op } from "./media.testing";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-widget-approval");
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

type Vault = Awaited<ReturnType<typeof makeVault>>;
const photoRoute = "widgetPhotos:get_widget_photos";
const canvasRoute = "widget:get_widget_canvas";
const denied = async (result: Promise<unknown>) => expect(await failure(result)).toMatchObject({ code: "42501" });

async function proof(owner: Vault, couple: string, route = photoRoute, epoch = "-") {
  const text = ["read1", owner.userId, owner.account.archive_id, owner.phone.device.id, couple, epoch, route].join(".");
  return { p_reader: text + "." + await owner.phone.sign(text) };
}

async function projection(owner: Vault, partner: string, couple: string, epoch: string) {
  const text = [
    "widget1", owner.userId, owner.account.archive_id, owner.phone.device.id, couple, partner, epoch, "widgetProjection:status",
  ].join(".");
  return { p_proof: text + "." + await owner.phone.sign(text) };
}

async function waiting() {
  const pair = await paired();
  const { alice, bob, period, coupleId } = pair;
  const next = await makeVault(bob, bob.account);
  await bob.as.mutation(api.encryption.replace_vault, await replacement(bob, next, "rotate"));
  const own = await projection(alice, bob.userId, coupleId, period.epoch.id);
  const read = await proof(alice, coupleId);
  const photos = () => alice.as.query(api.widgetPhotos.get_widget_photos, read);
  const status = () => alice.as.query(api.widgetProjection.status, own);
  return { ...pair, next, own, read, photos, status };
}

test("a pending status cannot authorize a read while a partner re-verifies", async () => {
  const { alice, bob, next, coupleId, period, photos, read, status } = await waiting();
  expect((await status()).status).toBe("approval_pending");
  await denied(photos());
  await denied(alice.as.query(api.widget.get_widget_canvas, await proof(alice, coupleId, canvasRoute)));
  await denied(alice.as.query(api.widget.get_widget_canvas, read));
  await denied(alice.as.query(api.widget.get_widget_canvas, { p_reader: read.p_reader.replace(photoRoute, canvasRoute) }));
  await denied(alice.as.query(api.widgetPhotos.get_widget_photos, await proof(alice, newUuid())));
  await denied(alice.as.query(api.widgetPhotos.get_widget_photos, await proof(alice, coupleId, photoRoute, period.epoch.id)));
  await denied(alice.as.query(api.letters.get_letters, await proof(alice, coupleId, "letters:get_letters")));
  await denied(bob.as.query(api.widgetPhotos.get_widget_photos, await proof(bob, coupleId)));
  await denied(bob.as.query(api.widgetPhotos.get_widget_photos, await proof(next, coupleId)));
  const fresh = await makePeriod(next, alice, coupleId, period);
  await next.as.mutation(api.encryption.propose_epoch, { epoch: fresh.epoch });
  expect((await status()).status).toBe("approval_pending");
  await denied(photos());
  await alice.as.mutation(api.encryption.accept_epoch, await acceptance(fresh, alice.phone));
  await denied(photos());
  expect((await status()).status).toBe("approval_pending");
  const approved = await projection(alice, bob.userId, coupleId, fresh.epoch.id);
  expect((await alice.as.query(api.widgetProjection.status, approved)).status).toBe("current");
  expect(await alice.as.query(api.widgetPhotos.get_widget_photos, await proof(alice, coupleId, photoRoute, fresh.epoch.id)))
    .toEqual({ from_me: null, from_partner: null });
});

test("a proposer who closed the app before acceptance keeps only the old preview until the next approval", async () => {
  const { alice, bob, next, coupleId, period, status } = await waiting();
  const fresh = await makePeriod(alice, next, coupleId, period);
  await alice.as.mutation(api.encryption.propose_epoch, { epoch: fresh.epoch });
  const updated = await projection(alice, bob.userId, coupleId, fresh.epoch.id);
  await denied(alice.as.query(api.widgetProjection.status, updated));
  await next.as.mutation(api.encryption.accept_epoch, await acceptance(fresh, next.phone));
  expect((await status()).status).toBe("approval_pending");
  expect((await alice.as.query(api.widgetProjection.status, updated)).status).toBe("current");
  await denied(alice.as.query(api.widgetPhotos.get_widget_photos, await proof(alice, coupleId, photoRoute, period.epoch.id)));
  await denied(bob.as.query(api.widgetProjection.status, await projection(bob, alice.userId, coupleId, period.epoch.id)));
});

test("a reunion with the same partner and couple never reinstates an earlier preview", async () => {
  const { t, alice, bob, coupleId, period } = await paired();
  const old = await projection(alice, bob.userId, coupleId, period.epoch.id);
  const prior = () => alice.as.query(api.widgetProjection.status, old);
  expect((await prior()).status).toBe("current");
  await alice.as.mutation(api.relationship.leave_relationship, op());
  await denied(prior());
  await t.run(async ctx => reopenCouple(ctx, (await getByUuid(ctx, "couples", coupleId))!, alice.userId));
  await denied(prior());
  const fresh = await makePeriod(alice, bob, coupleId, period);
  await alice.as.mutation(api.encryption.propose_epoch, { epoch: fresh.epoch });
  await denied(prior());
  await bob.as.mutation(api.encryption.accept_epoch, await acceptance(fresh, bob.phone));
  await denied(prior());
  const updated = await projection(alice, bob.userId, coupleId, fresh.epoch.id);
  expect((await alice.as.query(api.widgetProjection.status, updated)).status).toBe("current");
});

test("the status proof is limited to prior approval for the same owner, partner, device and route", async () => {
  const { t, alice, bob, next, coupleId, period, own, read, status, photos } = await waiting();
  expect(await status()).toEqual({ status: "approval_pending", active_revision_id: null, partner_photo_asset_id: null });
  await denied(alice.as.query(api.widgetProjection.status, { p_proof: read.p_reader }));
  await denied(alice.as.query(api.widgetPhotos.get_widget_photos, { p_reader: own.p_proof }));
  await denied(alice.as.query(api.widgetProjection.status, { p_proof: own.p_proof.replace(bob.userId, newUuid()) }));
  await denied(alice.as.query(api.widgetProjection.status, await projection(alice, newUuid(), coupleId, period.epoch.id)));
  await denied(alice.as.query(api.widgetProjection.status, await projection(alice, bob.userId, newUuid(), period.epoch.id)));
  await denied(alice.as.query(api.widgetProjection.status, await projection(alice, bob.userId, coupleId, newUuid())));
  await denied(bob.as.query(api.widgetProjection.status, own));
  for (const owner of [bob, next]) {
    await denied(bob.as.query(api.widgetProjection.status, await projection(owner, alice.userId, coupleId, period.epoch.id)));
  }
  await t.run(async ctx => {
    const device = await getByUuid(ctx, "encryption_devices", alice.phone.device.id);
    await ctx.db.patch(device!._id, { revoked_at: nowIso() });
  });
  await denied(status());
  await denied(photos());
});

test("a pending approval never overrides membership or entitlement loss", async () => {
  const { t, status, photos } = await waiting();
  await t.run(async ctx => {
    for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
  });
  await denied(status());
  await denied(photos());
  const other = await waiting();
  await endCouple(other.t, other.coupleId, other.alice.userId);
  await denied(other.status());
  await denied(other.photos());
});

test.each(["widget", "widgetPhoto"] as const)("a %s projection check returns only current visible identifiers", async kind => {
  const { t, alice, bob, coupleId, period } = await paired();
  const id = newUuid();
  const parent = newUuid();
  const canvas = newUuid();
  const date = nowIso();
  const base = { created_at: date, updated_at: date, moderation_status: "visible" as const };
  const widget = kind === "widget";
  const row = await t.run(async ctx => {
    widget
      ? (await ctx.db.insert("widget_canvases", { id: canvas, couple_id: coupleId, active_revision_id: parent, created_at: date, updated_at: date }),
        await ctx.db.insert("widget_drawing_revisions", {
          id: parent, canvas_id: canvas, author_user_id: alice.userId, payload_media_asset_id: id, ...base,
          format: "pkdrawing", format_version: 1, renderer_version: 1, compression: "none",
          payload_bytes: 512, uncompressed_bytes: 512, bounds: { sealed: "fixture" },
          client_decode_validated_at: date, client_renderer_version: "1", client_validation_version: "1",
        }))
      : await ctx.db.insert("widget_photos", {
        id: newUuid(), sender_user_id: alice.userId, media_asset_id: id, couple_id: coupleId, sent_at: date, updated_at: date,
      });
    return await ctx.db.insert("media_assets", {
      id, owner_user_id: alice.userId, couple_id: coupleId, ...base,
      reserved_parent_id: widget ? parent : newUuid(), reserved_by_client_operation_id: newUuid(),
      upload_purpose: widget ? "widget_drawing_payload" : "widget_photo",
      reserved_parent_kind: widget ? "widget_drawing_revision" : "widget_photo",
      bucket: widget ? "widget-drawings" : "couple-media", expected_bucket: widget ? "widget-drawings" : "couple-media",
      media_type: widget ? "drawing_payload" : "image", expected_media_type: widget ? "drawing_payload" : "image",
      storage_path: `${coupleId}/${id}.bin`, byte_size: 512, sha256: "0".repeat(64), mime_type: "application/octet-stream",
      encrypted_descriptor: "fixture", upload_finalized_at: date, upload_status: "finalized", upload_expires_at: date,
      storage_delete_status: "none", storage_delete_attempts: 0,
    });
  });
  const p_proof = (await projection(bob, alice.userId, coupleId, period.epoch.id)).p_proof;
  const status = () => bob.as.query(api.widgetProjection.status, { p_proof });
  const visible = {
    active_revision_id: widget ? parent : null,
    partner_photo_asset_id: widget ? null : id,
  };
  expect(await status()).toEqual({ status: "current", ...visible });
  await t.run(ctx => retireEpoch(ctx, coupleId, nowIso()));
  expect(await status()).toEqual({ status: "approval_pending", ...visible });
  await t.run(ctx => ctx.db.patch(row, { moderation_status: "hidden" }));
  expect(await status()).toEqual({ status: "approval_pending", active_revision_id: null, partner_photo_asset_id: null });
});
