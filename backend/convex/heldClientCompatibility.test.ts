import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { creation, makeVault } from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { TERMS_VERSION } from "./lib/terms";
import { op, setMediaEnv, storeBlob } from "./media.testing";
import { createCouple, newTest, type TestConvex, type TestUser } from "./test.setup";

// The held 1.0 client (20261207.2259, gateways at cd473d3ca) assigns its own
// asset id offline and keeps the same reserve, finalize and post operations.
// Replay those requests without adding fields from today's phone.
beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-14T12:00:00Z"));
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", "1");
  setMediaEnv();
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function queuedStory(t: TestConvex, owner: TestUser, couple: string) {
  const parent = {
    p_reserved_parent_kind: "story", p_reserved_parent_id: newUuid().toUpperCase(),
    p_upload_purpose: "story_photo", p_media_type: "image",
  };
  const asset = newUuid();
  const reserve = {
    ...parent, ...op(), p_couple_id: couple.toUpperCase(), p_media_asset_id: asset.toUpperCase(),
    p_file_extension: "jpg", p_accessibility_text: "A pier at dusk",
  };
  const [row] = await owner.as.mutation(api.media.create_pending_media_upload, reserve);
  expect(row).toMatchObject({ media_asset_id: asset, upload_url: expect.any(String) });
  const bytes = new TextEncoder().encode("synthetic photo " + asset);
  const finalize = {
    ...parent, ...op(), p_media_asset_id: reserve.p_media_asset_id,
    p_reserved_by_client_operation_id: reserve.p_client_operation_id,
    p_bucket: row.bucket, p_storage_path: row.storage_path,
    p_storage_id: await storeBlob(t, bytes, "image/jpeg"), p_mime_type: "image/jpeg",
    p_byte_size: bytes.length, p_sha256_hex: await sha256Hex(bytes), p_width: 80, p_height: 40,
  };
  const post = {
    ...op(), p_media_asset_id: reserve.p_media_asset_id,
    p_story_id: parent.p_reserved_parent_id, p_caption: "Walk with me?",
  };
  return {
    bytes, asset, id: post.p_story_id.toLowerCase(),
    reserve: () => owner.as.mutation(api.media.create_pending_media_upload, reserve),
    finalize: () => owner.as.mutation(api.media.finalize_media_upload, finalize),
    post: () => owner.as.mutation(api.stories.post_story, post),
  };
}

const cutovers = ["author enrollment", "reader enrollment", "deployment cutover"];

test.each(cutovers)("1.0 outbox, feed and downloads across %s", async (boundary) => {
  const t = newTest({ enforceLimits: true });
  const { first, second, coupleId } = await createCouple(t);
  const profile = { p_display_name: "June", p_profile_photo_asset_id: null };
  await first.as.mutation(api.identity.update_own_profile, profile);
  const launch = () => second.as.mutation(api.identity.launch, {});
  expect((await launch()).access.relationship_state).toMatchObject({
    couple_id: coupleId, partner_user_id: first.userId, partner_account_name: profile.p_display_name,
  });
  const terms = () => t.run(async (ctx) => (await getByUuid(ctx, "users", first.userId))!.accepted_terms_version);
  expect(await terms()).toBe(TERMS_VERSION);
  const note = { ...op(), p_text: "Meet by the water" };
  const setNote = () => first.as.mutation(api.stories.set_note, note);
  const sent = await setNote();
  const story = await queuedStory(t, first, coupleId);
  await story.finalize();
  const posted = await story.post();

  // The original replies were lost and the app is restarted.
  expect((await first.as.mutation(api.identity.launch, {})).profile?.display_name).toBe(profile.p_display_name);
  await story.reserve();
  expect(await story.finalize()).toMatchObject([{ media_asset_id: story.asset, upload_status: "finalized" }]);
  expect(await story.post()).toEqual(posted);
  expect(await setNote()).toEqual(sent);
  const page = () => second.as.query(api.stories.get_stories, {});
  expect(await page()).toMatchObject({
    couple_id: coupleId,
    notes: [{ text: note.p_text, user_id: first.userId, created_at: expect.any(String) }],
    stories: [{ id: story.id, author_user_id: first.userId, media_asset_id: story.asset,
      media_type: "image", width: 80, height: 40, created_at: expect.any(String),
      caption: "Walk with me?", accessibility_text: "A pier at dusk" }],
  });
  const download = () => second.as.mutation(api.media.get_media_signed_url, {
    p_media_asset_id: story.asset.toUpperCase(), p_expires_in_seconds: 600,
  });
  const [link] = await download();
  const url = new URL(link.signed_url);
  const read = () => t.fetch(url.pathname + url.search);
  expect(new Uint8Array(await (await read()).arrayBuffer())).toEqual(story.bytes);
  const pending = await queuedStory(t, second, coupleId);

  if (boundary === "deployment cutover") {
    vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
  } else {
    const member = boundary === "author enrollment" ? first : second;
    await member.as.mutation(api.encryption.create_vault, await creation(await makeVault(member)));
  }
  expect((await launch()).access.relationship_state?.partner_account_name).toBeNull();
  expect((await first.as.mutation(api.identity.launch, {})).profile?.display_name).toBeNull();
  expect(await terms()).toBe(TERMS_VERSION);
  await expect(first.as.mutation(api.identity.update_own_profile, profile)).rejects.toThrow(/42501/);
  await expect(setNote()).rejects.toThrow(/42501/);
  await expect(story.post()).rejects.toThrow(/42501/);
  await expect(story.finalize()).rejects.toThrow(/42501/);
  await expect(pending.reserve()).rejects.toThrow(/42501/);
  await expect(pending.finalize()).rejects.toThrow(/42501/);
  await expect(pending.post()).rejects.toThrow(/42501/);
  expect(await page()).toMatchObject({
    notes: [{ user_id: first.userId, text: null }],
    stories: [{ id: story.id, caption: null, accessibility_text: null }],
  });
  await expect(download()).rejects.toThrow(/42501/);

  // The old URL hasn't expired. Like an ended relationship, the transition
  // makes its target unavailable while the source is retained for import.
  const kept = await t.run(async (ctx) => {
    const file = await getByUuid(ctx, "media_assets", story.asset);
    const photo = await ctx.storage.get(file!.storage_id!);
    return {
      bytes: await photo!.arrayBuffer(),
      caption: (await getByUuid(ctx, "stories", story.id))!.caption,
      note: (await ctx.db.query("couple_notes").unique())!.text,
      pending: (await getByUuid(ctx, "media_assets", pending.asset))!.upload_status,
    };
  });
  expect(kept).toEqual({ bytes: story.bytes.buffer, caption: "Walk with me?", note: note.p_text, pending: "pending" });
  expect((await read()).status).toBe(404);
});
