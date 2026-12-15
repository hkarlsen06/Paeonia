import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import {
  acceptance, activate, approval, makePeriod, makeVault, pair, provision, replacement, request, signedItem,
} from "./encryptionTrust.testing";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { failure, op, setMediaEnv } from "./media.testing";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";
import { grantLifetime, newTest, type TestConvex } from "./test.setup";

type Owner = Awaited<ReturnType<typeof provision>>;
type Period = Awaited<ReturnType<typeof makePeriod>>;
type Drawing = Awaited<ReturnType<typeof protectedUpload>>;

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-13T12:00:00Z"));
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-drawing-recovery");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

function signer(owner: Owner, period: Period): ProtectedPair["alice"] {
  return {
    ...owner, archiveId: owner.account.archive_id, deviceId: owner.phone.device.id,
    root: { publicKey: owner.account.signing_key, sign: owner.issuer.sign },
    device: { publicKey: owner.phone.device.signing_key, sign: owner.phone.sign },
    seal: (kind, id, revision, text, audience = "s") => signedItem(owner, period, kind, id, revision, text, audience),
  };
}

async function draw(t: TestConvex, owner: Owner, peer: Owner, period: Period, canvas?: string) {
  const alice = signer(owner, period);
  const upload = await protectedUpload({
    t, alice, bob: signer(peer, period), epoch: period.epoch.id, coupleId: period.epoch.couple_id, pairId: newUuid(),
  }, {
    kind: "widget_drawing_revision", purpose: "widget_drawing_payload", type: "drawing_payload",
    audience: canvas ? "s" : "p", pathContext: canvas ? { canvas_id: canvas } : { first_day_draft: true },
  });
  await upload.finish();
  const id = upload.assetId;
  const args = {
    ...op(), p_payload_media_asset_id: id, p_payload_bytes: upload.bytes.length,
    p_bounds: { sealed: await alice.seal(canvas ? "widget_bounds" : "widget_draft_bounds", id, id, "{}", canvas ? "s" : "p") },
    p_sha256_hex: upload.sha, p_client_decode_validated_at: nowIso(),
    p_client_renderer_version: "1", p_client_validation_version: "1",
  };
  if (canvas) {
    await owner.as.mutation(api.widget.submit_widget_drawing_revision, {
      ...args, p_canvas_id: canvas, p_parent_revision_id: null,
    });
  } else {
    await owner.as.mutation(api.firstDay.save_first_day_drawing, args);
  }
  return upload;
}

async function gifts(both = false) {
  const t = newTest({ enforceLimits: true });
  const alice = await provision(t);
  const bob = await provision(t);
  await grantLifetime(t, alice.userId);
  await grantLifetime(t, bob.userId);
  const personal = await makePeriod(alice, bob, newUuid());
  const first = both ? await draw(t, alice, bob, personal) : null;
  const top = await draw(t, bob, alice, personal);
  const couple = await pair(alice, bob);
  const canvas = () => t.run(ctx => ctx.db.query("widget_canvases").unique());
  const retained = () => t.run(async ctx => ({
    asset: await getByUuid(ctx, "media_assets", top.assetId),
    revision: await getByUuid(ctx, "widget_drawing_revisions", top.parentId),
  }));
  return { t, alice, bob, couple, first, top, canvas, retained };
}

async function replace(owner: Owner, method: "abandon" | "rotate" | Owner) {
  const next = await makeVault(owner, owner.account);
  async function recover(peer: Owner) {
    const challenge = await request(owner, next.phone, "released");
    await peer.as.mutation(api.encryption.approve_device, await approval(challenge, peer.phone));
    return challenge;
  }
  const change = typeof method === "string" ? method : await recover(method);
  await owner.as.mutation(api.encryption.replace_vault, await replacement(owner, next, change));
  return next;
}

function grants(owner: Owner, peer: Owner, period: Period) {
  const scope = { p_couple_id: period.epoch.couple_id, p_epoch_id: period.epoch.id, p_partner_id: peer.userId };
  return {
    list: async () => (await owner.as.query(api.media.list_pre_pair_media, scope)).items.map(item => item.media.id),
    share: async (drawing: Drawing) => owner.as.mutation(api.media.share_pre_pair_media, {
      ...scope, p_media_asset_id: drawing.assetId,
      p_shared_descriptor: await signedItem(owner, period, "media_share_widget_drawing_payload", drawing.object,
        drawing.revision + ":" + period.epoch.id, "wrapped file key", "s"),
      p_bounds: { sealed: await signedItem(owner, period, "widget_bounds", drawing.assetId, drawing.assetId, "{}", "s") },
    }),
  };
}

test("loss before the first verification frees the canvas only at mutual approval and keeps the owner's file", async () => {
  const { t, alice, bob, couple, top, canvas, retained } = await gifts();
  const original = await retained();
  const next = await replace(await replace(bob, "abandon"), "rotate");
  const current = await makePeriod(next, alice, couple);
  await next.as.mutation(api.encryption.propose_epoch, { epoch: current.epoch });
  expect((await canvas())?.active_revision_id).toBe(top.parentId);
  await alice.as.mutation(api.encryption.accept_epoch, await acceptance(current, alice.phone));
  const [view] = await alice.as.query(api.widget.get_widget_canvas, {});
  expect(view).toMatchObject({ active_revision_id: null, payload_media_asset_id: null });
  const fresh = await draw(t, alice, next, current, view.canvas_id);
  expect((await canvas())?.active_revision_id).toBe(fresh.parentId);
  expect(await retained()).toEqual(original);
  const history = await alice.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: view.canvas_id });
  expect(history.find(row => row.revision_id === top.parentId)).toMatchObject({ payload_media_asset_id: null, bounds: null });
  const file = { p_media_asset_id: top.assetId };
  expect((await failure(alice.as.mutation(api.media.get_media_signed_url, file))).code).toBe("42501");
  const prefix = ["read1", next.userId, next.account.archive_id, next.phone.device.id,
    couple, current.epoch.id, "media:get_media_signed_url"].join(".");
  const [own] = await next.as.mutation(api.media.get_media_signed_url, {
    ...file, p_reader: prefix + "." + await next.phone.sign(prefix),
  });
  expect(own.media?.encrypted_descriptor).toBe(top.descriptor);
});

test("partner recovery restores the already shared drawing underneath the lost gift", async () => {
  const { alice, bob, couple, first, top, retained } = await gifts(true);
  const prior = await makePeriod(alice, bob, couple);
  await activate(alice, bob, prior);
  await grants(alice, bob, prior).share(first!);
  expect((await alice.as.query(api.widget.get_widget_canvas, {}))[0].active_revision_id).toBe(top.parentId);
  const original = await retained();
  const next = await replace(bob, alice);
  await activate(alice, next, await makePeriod(alice, next, couple, prior));
  expect((await alice.as.query(api.widget.get_widget_canvas, {}))[0]).toMatchObject({
    active_revision_id: first!.parentId, payload_media_asset_id: first!.assetId,
  });
  expect(await retained()).toEqual(original);
});

test("a replacement cannot regrant a lost personal drawing, even with a fresh signature", async () => {
  const { alice, bob, couple, first, top, canvas, retained } = await gifts(true);
  const original = await retained();
  const next = await replace(bob, "abandon");
  const current = await makePeriod(alice, next, couple);
  await activate(alice, next, current);
  const lost = grants(next, alice, current);
  expect(await lost.list()).toEqual([]);
  expect((await failure(lost.share(top))).code).toBe("42501");
  expect(await retained()).toEqual(original);
  expect((await canvas())?.active_revision_id).toBe(first!.parentId);
  const intact = grants(alice, next, current);
  expect(await intact.list()).toEqual([first!.assetId]);
  await intact.share(first!);
  expect(await intact.list()).toEqual([]);
});

test("a deleted parent cannot return when the covering gift is lost", async () => {
  const { t, alice, bob, couple, first, canvas } = await gifts(true);
  await t.run(async ctx => {
    const parent = await getByUuid(ctx, "widget_drawing_revisions", first!.parentId);
    await ctx.db.patch(parent!._id, { deleted_at: nowIso() });
  });
  const next = await replace(bob, "abandon");
  await activate(alice, next, await makePeriod(alice, next, couple));
  expect((await canvas())!.active_revision_id).toBeUndefined();
});

test("both lost gifts on a restored couple leave the original delivered drawing in place", async () => {
  const { t, alice, bob, couple, top, canvas } = await gifts();
  const prior = await makePeriod(alice, bob, couple);
  await activate(alice, bob, prior);
  await grants(bob, alice, prior).share(top);
  await alice.as.mutation(api.relationship.leave_relationship, op());
  vi.setSystemTime(Date.now() + 60_000);
  await draw(t, alice, bob, prior);
  const last = await draw(t, bob, alice, prior);
  const creator = await replace(alice, "abandon");
  const peer = await replace(bob, "abandon");
  const invite = await creator.as.mutation(api.pairing.create_pairing_invite, op());
  await peer.as.mutation(api.pairing.accept_pairing_invite, {
    ...op(), p_invite_code: invite.invite_code, p_restore: true,
  });
  await creator.as.mutation(api.pairing.answer_relationship_restore, {
    ...op(), p_invite_id: invite.invite_id, p_requester_user_id: peer.userId, p_restore: true,
  });
  expect((await canvas())?.active_revision_id).toBe(last.parentId);
  await activate(creator, peer, await makePeriod(creator, peer, couple, prior));
  expect((await canvas())?.active_revision_id).toBe(top.parentId);
});

test("a rotation preserves an unreleased gift and a later start over leaves the delivered drawing current", async () => {
  const { alice, bob, couple, top, canvas } = await gifts();
  const prior = await makePeriod(alice, bob, couple);
  await activate(alice, bob, prior);
  const rotated = await replace(bob, "rotate");
  const current = await makePeriod(rotated, alice, couple, prior);
  await activate(rotated, alice, current);
  expect((await canvas())?.active_revision_id).toBe(top.parentId);
  const intact = grants(rotated, alice, current);
  expect(await intact.list()).toEqual([top.assetId]);
  await intact.share(top);
  const next = await replace(rotated, "abandon");
  await activate(alice, next, await makePeriod(alice, next, couple, current));
  expect((await alice.as.query(api.widget.get_widget_canvas, {}))[0]).toMatchObject({
    active_revision_id: top.parentId, payload_media_asset_id: top.assetId,
  });
});
