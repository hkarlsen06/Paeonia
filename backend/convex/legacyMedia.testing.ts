import { expect } from "vitest";
import { api } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { encryptionAccount } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { setMediaEnv, storeBlob } from "./media.testing";

type MigratedKind = "story" | "profile" | "widget" | "gift" | "draft" | "chat" | "widgetPhoto";
export async function mediaFixture(kind: MigratedKind | "viewOnce" = "story") {
  setMediaEnv();
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const bytes = new TextEncoder().encode("old media " + newUuid());
  const sha = await sha256Hex(bytes);
  const date = nowIso();
  const id = newUuid();
  const parent = kind === "profile" ? alice.userId : newUuid();
  const operation = newUuid();
  const description = "owner only " + newUuid();
  const unpaired = kind === "draft";
  const chat = kind === "chat" || kind === "viewOnce";
  const widget = kind === "widget" || unpaired || kind === "gift";
  const mime = widget ? "application/octet-stream" : "image/jpeg";
  const type = widget ? "drawing_payload" : "image";
  const stored = await storeBlob(t, bytes, mime) as Id<"_storage">;
  const bucket = widget ? "widget-drawings" : kind === "profile" ? "profile-photos" : "couple-media";
  const purpose = widget ? "widget_drawing_payload" : kind === "profile" ? "profile_photo" :
    chat ? "thread_media" : kind === "widgetPhoto" ? "widget_photo" : "story_photo";
  const canvas = newUuid();
  const proof = (action: string) =>
    alice.seal("legacy_import", action, String(Date.now()), "", unpaired ? "p" : "s");
  const row = await t.run(async ctx => {
    const account = await encryptionAccount(ctx, alice.userId);
    await ctx.db.patch(account!._id, { import_phase: "offered" });
    const dates = { created_at: date, updated_at: date };
    const base = { ...dates, moderation_status: "visible" as const };
    await ctx.db.insert("media_storage_usage", { user_id: alice.userId, byte_size: bytes.length });
    if (unpaired) {
      const couple = (await getByUuid(ctx, "couples", coupleId))!;
      await ctx.db.patch(couple._id, { status: "ended" });
      await ctx.db.insert("first_day_drafts", {
        user_id: alice.userId, ...dates, drawing: {
          media_asset_id: id, revision_id: parent, payload_bytes: bytes.length, uncompressed_bytes: bytes.length,
          compression: "none", stroke_count: 5, point_count: 180, sha256: sha,
          bounds: { x: 11, y: 10, width: 100, height: 20, canvasSide: 360, accessibilityText: description },
          client_decode_validated_at: date, client_renderer_version: "1", client_validation_version: "1", saved_at: date,
        },
      });
    } else if (widget) {
      await ctx.db.insert("widget_canvases", { id: canvas, couple_id: coupleId, active_revision_id: parent, ...dates });
      await ctx.db.insert("widget_drawing_revisions", {
        id: parent, canvas_id: canvas, author_user_id: alice.userId, payload_media_asset_id: id, ...base,
        format: "pkdrawing", format_version: 1, renderer_version: 1, compression: "none",
        payload_bytes: bytes.length, uncompressed_bytes: bytes.length, stroke_count: 5, point_count: 180,
        bounds: { x: 11, y: 10, width: 100, height: 20, canvasSide: 360, accessibilityText: description },
        client_decode_validated_at: date, client_renderer_version: "1", client_validation_version: "1",
      });
    } else if (kind === "widgetPhoto") {
      await ctx.db.insert("widget_photos", {
        id: newUuid(), sender_user_id: alice.userId, media_asset_id: id, couple_id: coupleId,
        width: 32, height: 24, sent_at: date, updated_at: date,
      });
    } else if (kind === "profile") {
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", alice.userId)).unique();
      await ctx.db.patch(profile!._id, { profile_photo_asset_id: id });
    } else if (kind === "story") {
      await ctx.db.insert("stories", {
        id: parent, author_user_id: alice.userId, media_asset_id: id, couple_id: coupleId, ...dates,
      });
    } else {
      const thread = newUuid();
      await ctx.db.insert("conversation_threads", {
        id: thread, couple_id: coupleId, created_by_user_id: alice.userId, kind: "couple", ...base,
      });
      await ctx.db.insert("thread_messages", {
        id: parent, couple_id: coupleId, thread_id: thread, sender_user_id: alice.userId,
        view_once: kind === "viewOnce" ? "unopened" : undefined,
        view_once_expires_at: kind === "viewOnce" ? new Date(Date.now() + 10000).toISOString() : undefined,
        ...base,
      });
      await ctx.db.insert("thread_message_media", { message_id: parent, media_asset_id: id, sort_order: 1 });
    }
    return ctx.db.insert("media_assets", {
      id, owner_user_id: alice.userId, couple_id: kind === "profile" || unpaired ? undefined : coupleId, ...base,
      reserved_parent_id: parent, reserved_by_client_operation_id: operation, upload_purpose: purpose,
      reserved_parent_kind: widget ? "widget_drawing_revision" : kind === "profile" ? "profile_photo" :
        chat ? "thread_message_media" : kind === "widgetPhoto" ? "widget_photo" : "story",
      bucket, expected_bucket: bucket, media_type: type, expected_media_type: type,
      storage_path: unpaired || kind === "gift" ? `drafts/${alice.userId}/revisions/${parent}/drawing.pkdrawing` :
        widget ? `${coupleId}/${canvas}/revisions/${parent}/drawing.pkdrawing` :
        kind === "profile" ? `${alice.userId}/${id}.jpg` : `${coupleId}/image/${id}.jpg`,
      storage_id: stored, byte_size: bytes.length, sha256: sha, mime_type: mime, upload_finalized_at: date,
      width: widget ? undefined : 32, height: widget ? undefined : 24,
      accessibility_text: widget || kind === "profile" ? undefined : description,
      upload_status: "finalized", upload_expires_at: date, storage_delete_status: "none", storage_delete_attempts: 0,
    });
  });
  const begin = async () => alice.as.mutation(api.legacyImport.begin, { proof: await proof("begin") });
  const list = async () => alice.as.query(api.legacyMedia.discover, { proof: await proof("media-list:" + await sha256Hex("")) });
  const reserve = async () => {
    const { items } = await list();
    expect(items).toHaveLength(1);
    const { asset_id, version } = items[0]!;
    return alice.as.mutation(api.legacyMedia.reserve, {
      asset_id, version, proof: await proof(`media-reserve:${asset_id}:${version}`),
    });
  };
  const download = async (ticket: string, phase: "source" | "check", digest: string, viewer = alice) => {
    const action = `media-${phase}:${ticket}:${digest}`;
    const signed = await viewer.seal("legacy_import", action, String(Date.now()), "", unpaired ? "p" : "s");
    return viewer.as.fetch("/legacy-media", { headers: {
      "X-Paeonia-Ticket": ticket, "X-Paeonia-Proof": signed, "X-Paeonia-Phase": phase,
    } });
  };
  const asset = async () => t.run(ctx => getByUuid(ctx, "media_assets", id));
  return { ...pair, id, row, parent, date, operation, kind, description, purpose, type, bytes, stored, sha,
    proof, begin, list, reserve, download, asset };
}

export async function prepareMigration(kind: MigratedKind = "story") {
  const f = await mediaFixture(kind);
  await f.begin();
  const msg = await f.reserve();
  expect(msg.staged).toBeNull();
  const { ticket } = msg;
  const original = await f.download(ticket, "source", msg.version);
  expect(original.status).toBe(200);
  const challenge = original.headers.get("X-Paeonia-Challenge")!;
  expect(challenge).toBeTruthy();
  expect(new Uint8Array(await original.arrayBuffer())).toEqual(f.bytes);
  const encrypted = crypto.getRandomValues(new Uint8Array(f.bytes.length + 56));
  const storageId = await storeBlob(f.t, encrypted, "application/octet-stream") as Id<"_storage">;
  const digest = await sha256Hex(encrypted);
  const object = `${f.id}:${f.parent}:${f.type}`;
  const revision = `${f.operation}:${encrypted.length}:${digest}`;
  const descriptor = "protected metadata";
  const audience = kind === "profile" || kind === "draft" ? "p" : kind === "chat" ? "g" : "s";
  const envelopes = {
    ticket, storage_id: storageId, byte_size: encrypted.length, sha256: digest,
    encrypted_descriptor: await f.alice.seal(`media_${f.purpose}`, object, revision, descriptor, audience, true),
    shared_encrypted_descriptor: kind === "profile" ?
      await f.alice.seal("media_share_profile_photo", object, `${revision}:${f.epoch}`, descriptor, "s", true) : undefined,
    accessibility_text: kind === "profile" ? undefined :
      await f.alice.seal("media_description", kind === "chat" ? f.id : f.parent, ticket, f.description, kind === "draft" ? "p" : "g", true),
    sealed_bounds: kind === "draft" ? await f.alice.seal("widget_draft_bounds", f.id, f.id, "private bounds", "p", true) :
      f.type === "drawing_payload" ? await f.alice.seal("widget_bounds", f.id, f.id, "private bounds", "s", true) : undefined,
  };
  const stage = async (changes: Partial<typeof envelopes> = {}) => {
    const args = { ...envelopes, ...changes };
    const hash = await sha256Hex([
      challenge, args.storage_id, args.byte_size, args.sha256, args.encrypted_descriptor,
      args.shared_encrypted_descriptor ?? "", args.accessibility_text ?? "", args.sealed_bounds ?? "",
    ].join("\n"));
    return f.alice.as.mutation(api.legacyMedia.stage, { ...args, proof: await f.proof(`media-stage:${ticket}:${hash}`) });
  };
  const readback = async () => {
    const response = await f.download(ticket, "check", digest);
    expect(response.status).toBe(200);
    expect(new Uint8Array(await response.arrayBuffer())).toEqual(encrypted);
    return response.headers.get("X-Paeonia-Challenge")!;
  };
  const commit = async (nonce: string) => {
    const hash = await sha256Hex([f.id, nonce, digest].join("\n"));
    return f.alice.as.mutation(api.legacyMedia.commit, {
      proof: await f.proof(`media-commit:${ticket}:${hash}`), asset_id: f.id, ticket, sha256: digest, challenge: nonce,
    });
  };
  return { ...f, msg, encrypted, ticket, storageId, digest, envelopes, object, revision, stage, readback, commit };
}
