import { readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import type { ReaderCtx } from "./lib/db";
import { getByUuid } from "./lib/db";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { newUuid, uuidArg } from "./lib/ids";
import { isUsableMediaAsset } from "./lib/mediaAssetState";
import { requireMediaProtection } from "./lib/mediaEncryption";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { consumeRateLimit } from "./lib/rateLimits";
import { nowIso } from "./lib/time";
import { notifyPartnerOfWidgetPhoto, senderWidgetPhoto, widgetPhotoView } from "./lib/widgetPhotos";

// The photo widget. Each person has at most one photo on their partner's Home Screen widget, and a
// new send replaces it.
//
// Only 1.0.0 to 1.0.2 have this widget. Keep it until `user_devices.app_version` shows none of them in
// use. Later apps still download these photos in the data export.

/** The caller's entitled couple and their active partner, or a 42501 failure. */
async function requireCoupleWithPartner(ctx: ReaderCtx, userId: string): Promise<{ coupleId: string; partnerUserId: string }> {
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
  if (!partner) return fail("42501", "an active partner is required");
  return { coupleId, partnerUserId: partner.user_id };
}

/**
 * Puts the caller's finalized `widget_photo` upload on the partner's widget, in place of the photo
 * that was there. The old photo's file is queued for deletion. Pushes the partner's widget, and
 * alerts the partner when their Drawings notifications are on.
 *
 * Result: `{ id, media_asset_id, sent_at }`.
 */
export const send_widget_photo = mutation({
  args: { p_media_asset_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const assetId = uuidArg(args.p_media_asset_id);
    // Before the replay check too, so a replay never answers someone who lost access.
    const { coupleId, partnerUserId } = await requireCoupleWithPartner(ctx, userId);
    const asset = await getByUuid(ctx, "media_assets", assetId);
    if (!asset || asset.owner_user_id !== userId || asset.couple_id !== coupleId) {
      return fail("42501", "widget photo is not available");
    }
    if (
      asset.upload_purpose !== "widget_photo" ||
      asset.reserved_parent_kind !== "widget_photo" ||
      asset.media_type !== "image" ||
      !isUsableMediaAsset(asset)
    ) {
      return fail("23514", "widget photo is not usable");
    }

    await requireMediaProtection(ctx, userId, asset);
    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "send_widget_photo",
        scope: "widget_photos",
        request: ["send_widget_photo", assetId],
      }),
      async () => {
        await consumeRateLimit(ctx, "widgetPhoto", userId);
        const now = nowIso();
        const existing = await senderWidgetPhoto(ctx, coupleId, userId);
        const fields = { media_asset_id: assetId, sent_at: now, updated_at: now };
        let id: string;
        if (existing) {
          id = existing.id;
          await ctx.db.patch(existing._id, fields);
          if (existing.media_asset_id !== assetId) await queueOrphanedMediaAssetForDelete(ctx, existing.media_asset_id);
        } else {
          id = newUuid();
          await ctx.db.insert("widget_photos", { id, couple_id: coupleId, sender_user_id: userId, ...fields });
        }
        await notifyPartnerOfWidgetPhoto(ctx, {
          coupleId,
          senderUserId: userId,
          partnerUserId,
          changeKey: `${assetId}:${now}`,
          alert: true,
        });
        return { id, media_asset_id: assetId, sent_at: now };
      },
    );
  },
});

/** Takes the caller's photo off the partner's widget and queues its file for deletion. Taking off nothing is fine. */
export const remove_widget_photo = mutation({
  args: { ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId, partnerUserId } = await requireCoupleWithPartner(ctx, userId);
    return await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "remove_widget_photo",
        scope: "widget_photos",
        request: ["remove_widget_photo"],
      }),
      async () => {
        const existing = await senderWidgetPhoto(ctx, coupleId, userId);
        if (!existing) return { removed: false };
        await consumeRateLimit(ctx, "widgetPhoto", userId);
        await ctx.db.delete(existing._id);
        await queueOrphanedMediaAssetForDelete(ctx, existing.media_asset_id);
        await notifyPartnerOfWidgetPhoto(ctx, {
          coupleId,
          senderUserId: userId,
          partnerUserId,
          changeKey: `${existing.media_asset_id}:removed`,
          alert: false,
        });
        return { removed: true };
      },
    );
  },
});

/**
 * The photo the partner put on the caller's widget (`from_partner`) and the one the caller put on
 * the partner's (`from_me`). Each is null when there is none, or while moderation hides its file.
 * Fails with 42501 without an entitled couple, which tells the widget to remove its photo.
 */
export const get_widget_photos = readerQuery("widgetPhotos:get_widget_photos", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const photos = await ctx.db
      .query("widget_photos")
      .withIndex("by_couple_id_sender_user_id", (q) => q.eq("couple_id", coupleId))
      .collect();
    return {
      from_partner: await widgetPhotoView(ctx, photos.find((photo) => photo.sender_user_id !== userId)),
      from_me: await widgetPhotoView(ctx, photos.find((photo) => photo.sender_user_id === userId)),
    };
  },
});
