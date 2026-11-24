// Operator functions for App Store review access. Run them with
// `npx convex run review:<name> '<json args>'`. None are callable by the app.
import { v } from "convex/values";
import { internalMutation, internalQuery } from "./_generated/server";
import { fail, uniqueViolation } from "./lib/errors";
import { newUuid, optionalTimestampArg, uuidArg } from "./lib/ids";
import { storageSha256Hex } from "./lib/mediaAssets";
import { addStoredMediaBytes } from "./lib/mediaStorage";
import { updateProfile } from "./lib/profiles";
import {
  ensureReviewPartner,
  findActiveReviewAccessCode,
  hashReviewAccessCode,
  issueReviewAccessCode,
  redeemReviewAccess,
  resetReviewDemo,
} from "./lib/reviewAccess";
import { addDaysToInstant, nowIso } from "./lib/time";
import { REVIEW_DEMO_MEDIA, REVIEW_DEMO_MEDIA_KEYS, REVIEW_DEMO_PORTRAITS } from "./lib/reviewDemoMedia";
import { reviewDemoStagedMedia, reviewScenario } from "./lib/validators";

/** Port of `internal.issue_review_access_code`. Returns the new code id. */
export const issue_review_access_code = internalMutation({
  args: {
    p_code: v.string(),
    p_seeded_partner_user_id: v.optional(v.union(v.null(), v.string())),
    p_scenario: v.optional(reviewScenario),
    p_expires_at: v.optional(v.union(v.null(), v.string())),
    p_max_redemptions: v.optional(v.number()),
  },
  handler: async (ctx, args) =>
    await issueReviewAccessCode(ctx, {
      code: args.p_code,
      seededPartnerUserId: args.p_seeded_partner_user_id ? uuidArg(args.p_seeded_partner_user_id) : undefined,
      scenario: args.p_scenario ?? "pre_paired_paywalled",
      // Omitted means 30 days. An explicit null means the code never expires.
      expiresAt:
        args.p_expires_at === undefined ? addDaysToInstant(nowIso(), 30) : optionalTimestampArg(args.p_expires_at),
      maxRedemptions: args.p_max_redemptions ?? 1,
    }),
});

/** Port of `internal.revoke_review_access_codes`. Returns the number of codes revoked. */
export const revoke_review_access_codes = internalMutation({
  args: {},
  handler: async (ctx) => {
    const codes = await ctx.db
      .query("review_access_codes")
      .withIndex("by_status_expires_at", (q) => q.eq("status", "active"))
      .collect();
    const now = nowIso();
    for (const code of codes) {
      await ctx.db.patch(code._id, { status: "revoked", revoked_at: now });
    }
    return codes.length;
  },
});

/** Port of `internal.hash_review_access_code`. Returns the SHA-256 as lowercase hex. */
export const hash_review_access_code = internalQuery({
  args: { p_code: v.string() },
  handler: async (_ctx, args) => await hashReviewAccessCode(args.p_code),
});

/** Port of `internal.find_active_review_access_code`. Returns the code row or null. */
export const find_active_review_access_code = internalQuery({
  args: { p_code: v.string() },
  handler: async (ctx, args) => await findActiveReviewAccessCode(ctx, args.p_code),
});

/** Port of `internal.redeem_review_access`. Returns the couple id. */
export const redeem_review_access = internalMutation({
  args: { p_code_id: v.string(), p_reviewer_user_id: v.string() },
  handler: async (ctx, args) =>
    await redeemReviewAccess(ctx, uuidArg(args.p_code_id), uuidArg(args.p_reviewer_user_id)),
});

/** Port of `internal.ensure_review_partner`. */
export const ensure_review_partner = internalMutation({
  args: { p_user_id: v.string(), p_display_name: v.string() },
  handler: async (ctx, args) => {
    await ensureReviewPartner(ctx, uuidArg(args.p_user_id), args.p_display_name);
    return null;
  },
});

/** Port of `internal.register_review_demo_partner`. The user must already have signed in once. */
export const register_review_demo_partner = internalMutation({
  args: { p_slot: v.number(), p_user_id: v.string(), p_display_name: v.string() },
  handler: async (ctx, args) => {
    const userId = uuidArg(args.p_user_id);
    const displayName = args.p_display_name.trim();
    if (!Number.isInteger(args.p_slot) || args.p_slot < 1 || args.p_slot > 9) {
      return fail("23514", 'new row for relation "review_demo_partners" violates check constraint "review_demo_partners_slot_check"');
    }
    if (displayName.length < 1 || displayName.length > 80) {
      return fail(
        "23514",
        'new row for relation "review_demo_partners" violates check constraint "review_demo_partners_display_name_check"',
      );
    }
    const user = await ctx.db
      .query("users")
      .withIndex("by_uuid", (q) => q.eq("id", userId))
      .unique();
    if (!user) {
      return fail(
        "23503",
        'insert or update on table "review_demo_partners" violates foreign key constraint "review_demo_partners_user_id_fkey"',
      );
    }
    const takenBy = await ctx.db
      .query("review_demo_partners")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId))
      .unique();
    if (takenBy && takenBy.slot !== args.p_slot) {
      return uniqueViolation("review_demo_partners_user_unique");
    }
    const now = nowIso();
    const existing = await ctx.db
      .query("review_demo_partners")
      .withIndex("by_slot", (q) => q.eq("slot", args.p_slot))
      .unique();
    if (existing) {
      await ctx.db.patch(existing._id, { user_id: userId, display_name: args.p_display_name, updated_at: now });
    } else {
      await ctx.db.insert("review_demo_partners", {
        slot: args.p_slot,
        user_id: userId,
        display_name: args.p_display_name,
        created_at: now,
        updated_at: now,
      });
    }
    await ensureReviewPartner(ctx, userId, args.p_display_name);
    return null;
  },
});

/** Port of `internal.list_review_demo_partners`. */
export const list_review_demo_partners = internalQuery({
  args: {},
  handler: async (ctx) => {
    const partners = await ctx.db.query("review_demo_partners").collect();
    return partners
      .sort((a, b) => a.slot - b.slot)
      .map((partner) => ({ slot: partner.slot, user_id: partner.user_id, display_name: partner.display_name }));
  },
});

/** Port of `internal.reset_review_demo`. Returns the number of demo couples deleted. */
export const reset_review_demo = internalMutation({
  args: {},
  handler: async (ctx) => await resetReviewDemo(ctx),
});

/** Upload URLs for the mint script's demo files, `p_count` of them. Each takes one file. */
export const generate_review_demo_upload_urls = internalMutation({
  args: { p_count: v.number() },
  handler: async (ctx, args) => {
    if (!Number.isInteger(args.p_count) || args.p_count < 1 || args.p_count > REVIEW_DEMO_MEDIA_KEYS.length) {
      return fail("23514", "upload url count is out of range");
    }
    const urls: string[] = [];
    for (let index = 0; index < args.p_count; index++) urls.push(await ctx.storage.generateUploadUrl());
    return urls;
  },
});

/**
 * Keeps the uploaded files of `lib/reviewDemoMedia.ts` for the next demo couple of the partner in
 * `p_slot`, one stored file per key. Each file must have the size, type and SHA-256 its entry
 * names, and belong to nothing else. Deletes the files staged for the partner before.
 */
export const stage_review_demo_media = internalMutation({
  args: { p_slot: v.number(), p_media: reviewDemoStagedMedia },
  handler: async (ctx, args) => {
    const partner = await ctx.db
      .query("review_demo_partners")
      .withIndex("by_slot", (q) => q.eq("slot", args.p_slot))
      .unique();
    if (!partner) return fail("23503", `no review demo partner is registered in slot ${args.p_slot}`);
    const storageIds = Object.values(args.p_media);
    if (new Set(storageIds).size !== storageIds.length) fail("23514", "each staged file needs its own upload");
    const others = (await ctx.db.query("review_demo_partners").collect()).filter((row) => row._id !== partner._id);
    for (const key of REVIEW_DEMO_MEDIA_KEYS) {
      const file = REVIEW_DEMO_MEDIA[key];
      const storageId = args.p_media[key];
      const blob = await ctx.db.system.get(storageId);
      if (!blob) return fail("22023", `staged ${key} was not uploaded`);
      if (blob.size !== file.bytes || storageSha256Hex(blob.sha256) !== file.sha256 || blob.contentType !== file.contentType) {
        fail("23514", `staged ${key} is not ${file.path}`);
      }
      const taken =
        (await ctx.db.query("media_assets").withIndex("by_storage_id", (q) => q.eq("storage_id", storageId)).first()) !== null ||
        others.some((row) => row.staged_media && Object.values(row.staged_media).includes(storageId));
      if (taken) fail("23505", `staged ${key} already belongs to something else`);
    }
    for (const storageId of Object.values(partner.staged_media ?? {})) {
      if (!storageIds.includes(storageId) && (await ctx.db.system.get(storageId))) await ctx.storage.delete(storageId);
    }
    await ctx.db.patch(partner._id, { staged_media: args.p_media, updated_at: nowIso() });
    return null;
  },
});

/**
 * Makes the uploaded `p_storage_id` the profile photo of the demo partner in `p_slot` and gives
 * them that slot's avatar decoration (`REVIEW_DEMO_PORTRAITS`). The file must be the slot's
 * portrait and belong to nothing else. The photo it replaces is left for the orphaned media sweep.
 */
export const set_review_demo_partner_portrait = internalMutation({
  args: { p_slot: v.number(), p_storage_id: v.id("_storage") },
  handler: async (ctx, args) => {
    const partner = await ctx.db
      .query("review_demo_partners")
      .withIndex("by_slot", (q) => q.eq("slot", args.p_slot))
      .unique();
    if (!partner) return fail("23503", `no review demo partner is registered in slot ${args.p_slot}`);
    const portrait = REVIEW_DEMO_PORTRAITS[args.p_slot as keyof typeof REVIEW_DEMO_PORTRAITS];
    if (!portrait) return fail("23514", `slot ${args.p_slot} has no review demo portrait`);
    const blob = await ctx.db.system.get(args.p_storage_id);
    if (!blob) return fail("22023", "the portrait was not uploaded");
    if (blob.size !== portrait.bytes || storageSha256Hex(blob.sha256) !== portrait.sha256 || blob.contentType !== portrait.contentType) {
      fail("23514", `the portrait is not ${portrait.path}`);
    }
    if (await ctx.db.query("media_assets").withIndex("by_storage_id", (q) => q.eq("storage_id", args.p_storage_id)).first()) {
      fail("23505", "the portrait already belongs to something else");
    }
    const profile = await ctx.db
      .query("profiles")
      .withIndex("by_user_id", (q) => q.eq("user_id", partner.user_id))
      .unique();
    if (!profile) return fail("23503", `the review demo partner in slot ${args.p_slot} has no profile`);

    const now = nowIso();
    const assetId = newUuid();
    await addStoredMediaBytes(ctx, partner.user_id, portrait.bytes);
    await ctx.db.insert("media_assets", {
      id: assetId,
      owner_user_id: partner.user_id,
      reserved_parent_kind: "profile_photo",
      reserved_parent_id: partner.user_id,
      reserved_by_client_operation_id: newUuid(),
      bucket: "profile-photos",
      storage_path: `${partner.user_id}/${assetId}.jpg`,
      media_type: "image",
      upload_purpose: "profile_photo",
      expected_media_type: "image",
      expected_bucket: "profile-photos",
      mime_type: portrait.contentType,
      byte_size: portrait.bytes,
      sha256: portrait.sha256,
      width: portrait.width,
      height: portrait.height,
      upload_status: "finalized",
      upload_expires_at: now,
      upload_finalized_at: now,
      moderation_status: "visible",
      storage_delete_status: "none",
      storage_delete_attempts: 0,
      storage_id: args.p_storage_id,
      created_at: now,
      updated_at: now,
    });
    await updateProfile(ctx, profile, { profile_photo_asset_id: assetId, avatar_decoration: portrait.decoration });
    return null;
  },
});
