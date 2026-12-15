import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { isUsableMediaAsset } from "./mediaAssetState";
import { mediaReference } from "./mediaEncryption";
import { queueOrphanedMediaAssetForDelete } from "./mediaOrphans";
import { enqueuePartnerNotification, enqueueWidgetPushForUser } from "./notifications";
import { nameForViewer } from "./partnerNames";

/**
 * The photo widget: each person puts one photo on their partner's Home Screen widget, and a new one
 * replaces it (`widgetPhotos.ts`). The deep link opens the photo screen in the app.
 */
export const WIDGET_PHOTO_DEEP_LINK = "paeonia://widget/photo";

/** A photo as `widgetPhotos:get_widget_photos` shows it, or null while its file can't be shown. */
export async function widgetPhotoView(ctx: ReaderCtx, viewerUserId: string, photo: Doc<"widget_photos"> | undefined) {
  if (!photo) return null;
  const asset = await getByUuid(ctx, "media_assets", photo.media_asset_id);
  if (!asset || !isUsableMediaAsset(asset) || asset.owner_user_id !== photo.sender_user_id ||
      asset.couple_id !== photo.couple_id || asset.upload_purpose !== "widget_photo") return null;
  return {
    id: photo.id,
    media_asset_id: photo.media_asset_id,
    ...(asset.encrypted_descriptor
      ? { encrypted_media: mediaReference(asset, asset.encrypted_descriptor), sender_user_id: photo.sender_user_id }
      : { width: photo.width, height: photo.height }),
    sent_at: photo.sent_at,
    // What the viewer calls the sender: their nickname for the partner, or the sender's own name.
    sender_name: await nameForViewer(ctx, viewerUserId, photo.sender_user_id),
  };
}

/** The photo `senderUserId` put on their partner's widget in this couple. */
export async function senderWidgetPhoto(
  ctx: ReaderCtx,
  coupleId: string,
  senderUserId: string,
): Promise<Doc<"widget_photos"> | null> {
  return await ctx.db
    .query("widget_photos")
    .withIndex("by_couple_id_sender_user_id", (q) => q.eq("couple_id", coupleId).eq("sender_user_id", senderUserId))
    .unique();
}

/**
 * Tells the partner's phone that the photo on their widget changed: a WidgetKit push reloads the
 * widget, a silent push lets an open app reload it, and for a new photo an alert, which follows the
 * partner's Drawings setting (`widget_updates_enabled`). No payload names the photo or its file.
 * `changeKey` tells one change from the next, so a send and a later removal are never deduplicated.
 */
export async function notifyPartnerOfWidgetPhoto(
  ctx: WriterCtx,
  args: { coupleId: string; senderUserId: string; partnerUserId: string; changeKey: string; alert: boolean },
): Promise<void> {
  const payload = {
    type: "widget_photo_updated",
    couple_id: args.coupleId,
    actor_user_id: args.senderUserId,
    route: "widget_photo",
    deeplink: WIDGET_PHOTO_DEEP_LINK,
  };
  try {
    await enqueueWidgetPushForUser(ctx, {
      recipient_user_id: args.partnerUserId,
      kind: "widget_updated",
      payload: { type: payload.type, couple_id: payload.couple_id, actor_user_id: payload.actor_user_id },
      dedupe_key: `widgetkit-photo:${args.changeKey}`,
      apns_collapse_id: `widget-photo:${args.coupleId}`,
      scheduled_for: null,
    });
  } catch {
    // WidgetKit push delivery must never make sending a photo fail.
  }
  await enqueuePartnerNotification(ctx, {
    couple_id: args.coupleId,
    actor_user_id: args.senderUserId,
    kind: "widget_photo_updated",
    payload,
    dedupe_key: `widget_photo_updated:${args.changeKey}`,
    apns_push_type: "background",
    apns_collapse_id: `widget-photo:${args.coupleId}`,
  });
  if (!args.alert) return;
  await enqueuePartnerNotification(ctx, {
    couple_id: args.coupleId,
    actor_user_id: args.senderUserId,
    kind: "widget_photo_updated",
    payload,
    dedupe_key: `widget_photo_updated_alert:${args.changeKey}`,
    apns_push_type: "alert",
    apns_collapse_id: `widget-photo-alert:${args.coupleId}`,
  });
}

/** Deletes the photos a person put on their partner's widget and queues their files for deletion. */
export async function deleteUserWidgetPhotos(ctx: WriterCtx, userId: string): Promise<void> {
  const photos = await ctx.db
    .query("widget_photos")
    .withIndex("by_sender_user_id", (q) => q.eq("sender_user_id", userId))
    .collect();
  for (const photo of photos) await ctx.db.delete(photo._id);
  for (const photo of photos) await queueOrphanedMediaAssetForDelete(ctx, photo.media_asset_id);
}
