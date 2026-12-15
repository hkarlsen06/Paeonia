import { v } from "convex/values";
import type { Doc } from "../_generated/dataModel";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./access";
import { assertNoPendingAccountDeletion } from "./accountDeletion";
import { getByUuid, withUpdatedAt, type ReaderCtx, type WriterCtx } from "./db";
import { currentEncryptionEpoch, refuseEncryption, sealedHeader } from "./encryption";
import { firstDayDrawingArchiveState } from "./firstDay";
import { uuidArg } from "./ids";
import { isJsonObject } from "./json";
import { isUsableMediaAsset } from "./mediaAssetState";
import { canReadMediaAsset } from "./mediaAssets";
import { hasCurrentTransfer, mediaReference, requireMediaTransfer } from "./mediaEncryption";
import { notifyWidgetDrawing, requireWidgetBounds } from "./widgetDrawings";

export const transferScope = {
  p_couple_id: v.string(),
  p_partner_id: v.string(),
  p_epoch_id: v.string(),
};

type Scope = { userId: string; coupleId: string; partnerId: string; epoch: string };
type Asset = Doc<"media_assets">;

export async function requireTransferScope(
  ctx: ReaderCtx, userId: string, args: { p_couple_id: string; p_partner_id: string; p_epoch_id: string },
): Promise<Scope> {
  await assertNoPendingAccountDeletion(ctx, userId);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const partnerId = uuidArg(args.p_partner_id);
  const [members, epoch] = await Promise.all([listActiveMembers(ctx, coupleId), currentEncryptionEpoch(ctx, coupleId)]);
  if (coupleId !== uuidArg(args.p_couple_id) || partnerId === userId || members.length !== 2 ||
      !members.some((member) => member.user_id === partnerId) ||
      !epoch?.accepted_by || epoch.id !== uuidArg(args.p_epoch_id)) return refuseEncryption();
  return { userId, coupleId, partnerId, epoch: epoch.id };
}

async function currentPhoto(ctx: ReaderCtx, userId: string) {
  const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", userId)).unique();
  if (!profile || profile.moderation_status !== "visible" || profile.deleted_at) return undefined;
  return profile.profile_photo_asset_id ?? profile.provider_profile_photo_asset_id;
}

function isPersonal(asset: Asset, scope: Scope): asset is Asset & { encrypted_descriptor: string } {
  return asset.owner_user_id === scope.userId && isUsableMediaAsset(asset) && !!asset.encrypted_descriptor &&
    sealedHeader(asset.encrypted_descriptor).audience === "p";
}

async function materializedDrawing(ctx: ReaderCtx, asset: Asset, scope: Scope) {
  if (asset.upload_purpose !== "widget_drawing_payload" || asset.couple_id !== scope.coupleId ||
      asset.storage_path !== `drafts/${scope.userId}/revisions/${asset.reserved_parent_id}/drawing.bin` ||
      !(await canReadMediaAsset(ctx, scope.userId, asset))) return null;
  const drawing = await getByUuid(ctx, "widget_drawing_revisions", asset.reserved_parent_id);
  if (drawing?.payload_media_asset_id !== asset.id || drawing.author_user_id !== scope.userId) return null;
  if (!asset.shared_encrypted_descriptor && await firstDayDrawingArchiveState(ctx, asset) !== "retained") return null;
  return drawing;
}

/** The selected profile photo and materialized gifts in this exact couple only.
 * Never share pending, replaced, abandoned or previous-couple drawings. */
export async function prePairMedia(ctx: ReaderCtx, scope: Scope, cursor: string | null) {
  const photoId = !cursor && await currentPhoto(ctx, scope.userId);
  const photo = photoId ? await getByUuid(ctx, "media_assets", photoId) : null;
  const prefix = `drafts/${scope.userId}/revisions/`;
  const page = await ctx.db.query("media_assets")
    .withIndex("by_bucket_storage_path", (q) => q.eq("bucket", "widget-drawings")
      .gte("storage_path", prefix).lt("storage_path", prefix + "\uffff"))
    .paginate({ cursor, numItems: 24 });
  const items = [];
  if (photo && photo.upload_purpose === "profile_photo" && photo.reserved_parent_id === scope.userId &&
      isPersonal(photo, scope) && !(await hasCurrentTransfer(ctx, photo, scope.coupleId))) {
    items.push({ media: mediaReference(photo, photo.encrypted_descriptor) });
  }
  for (const asset of page.page) {
    if (!isPersonal(asset, scope) || asset.shared_encrypted_descriptor) continue;
    const drawing = await materializedDrawing(ctx, asset, scope);
    if (drawing) items.push({ media: mediaReference(asset, asset.encrypted_descriptor), bounds: drawing.bounds });
  }
  return { items, cursor: page.isDone ? null : page.continueCursor };
}

export async function sharePrePairMedia(
  ctx: WriterCtx, scope: Scope, args: { p_media_asset_id: string; p_shared_descriptor: string; p_bounds?: unknown },
) {
  const asset = await getByUuid(ctx, "media_assets", uuidArg(args.p_media_asset_id));
  const shared = args.p_shared_descriptor;
  if (!asset || !isPersonal(asset, scope) || !asset.byte_size || !asset.sha256) return refuseEncryption();
  await requireMediaTransfer(ctx, asset, shared, asset.byte_size, asset.sha256);
  if (sealedHeader(shared).epoch !== scope.epoch) return refuseEncryption();
  if (asset.upload_purpose === "profile_photo") {
    if (asset.reserved_parent_id !== scope.userId || asset.id !== await currentPhoto(ctx, scope.userId) ||
        args.p_bounds !== undefined) return refuseEncryption();
  } else {
    const drawing = await materializedDrawing(ctx, asset, scope);
    if (!drawing || !isJsonObject(drawing.bounds) || !isJsonObject(args.p_bounds)) return refuseEncryption();
    await requireWidgetBounds(ctx, asset, args.p_bounds, asset.id);
    // A response may be lost. Do not replay the original description over a later edit.
    if (asset.shared_encrypted_descriptor) {
      if (asset.shared_encrypted_descriptor !== shared || drawing.bounds.sealed !== args.p_bounds.sealed) {
        return refuseEncryption();
      }
      return;
    }
    if ((drawing.bounds.accessibilityText !== undefined) !== (args.p_bounds.accessibilityText !== undefined)) {
      return refuseEncryption();
    }
    await ctx.db.patch(drawing._id, withUpdatedAt({ bounds: args.p_bounds }));
    const canvas = await getByUuid(ctx, "widget_canvases", drawing.canvas_id);
    if (canvas?.active_revision_id === drawing.id && canvas.couple_id === scope.coupleId) {
      const couple = await getByUuid(ctx, "couples", scope.coupleId);
      await notifyWidgetDrawing(ctx, canvas, drawing, couple?.created_by_user_id === scope.partnerId);
    }
  }
  if (asset.shared_encrypted_descriptor !== shared) {
    await ctx.db.patch(asset._id, withUpdatedAt({ shared_encrypted_descriptor: shared }));
  }
}
