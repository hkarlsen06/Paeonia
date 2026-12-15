import { v } from "convex/values";
import { query } from "./_generated/server";
import { requireUserId } from "./lib/auth";
import { getByUuid, type ReaderCtx } from "./lib/db";
import { activeEncryptionDevice, refuseEncryption, requireUnbrokenPair, verifySignature } from "./lib/encryption";
import { isUsableMediaAsset } from "./lib/mediaAssetState";
import { payloadIsVisible } from "./lib/widgetDrawings";
import { senderWidgetPhoto } from "./lib/widgetPhotos";
import { canAccessCoupleContent } from "./lib/access";
import { checkedPair } from "./lib/encryptionTrust";

/** WidgetKit has a key for existing local previews, never the device signing
 * key. A dedicated statement from the app authorizes comparing two identifiers.
 * It does not authorize reading either protected feed or downloading a file. */
export const status = query({
  args: { p_proof: v.string() },
  handler: async (ctx, { p_proof: proof }) => {
    const userId = await requireUserId(ctx);
    if (proof.length > 512) return refuseEncryption();
    const [version, user, archive, device, couple, partner, period, route, signature, extra] = proof.split(".", 10);
    if (version !== "widget1" || user !== userId || route !== "widgetProjection:status" || extra !== undefined ||
        !archive || !device || !couple || !partner || !period || !signature) return refuseEncryption();
    const verified = await activeEncryptionDevice(ctx, user, device, archive);
    await verifySignature(verified.signing_key, proof.slice(0, proof.lastIndexOf(".")), signature);
    const pending = await widgetApprovalPending(ctx, user, archive, couple, partner, period);

    const [drawing, photo] = await Promise.all([currentDrawing(ctx, user, couple), currentPhoto(ctx, partner, couple)]);
    return {
      status: pending ? "approval_pending" as const : "current" as const,
      active_revision_id: drawing, partner_photo_asset_id: photo,
    };
  },
});

async function currentDrawing(ctx: ReaderCtx, user: string, couple: string) {
  const canvas = await ctx.db.query("widget_canvases").withIndex("by_couple_id", q => q.eq("couple_id", couple)).unique();
  if (!canvas?.active_revision_id || canvas.deleted_at) return null;
  const row = await getByUuid(ctx, "widget_drawing_revisions", canvas.active_revision_id);
  if (!row || row.canvas_id !== canvas.id) return null;
  const asset = await getByUuid(ctx, "media_assets", row.payload_media_asset_id);
  return asset?.encrypted_descriptor && asset.couple_id === couple && asset.owner_user_id === row.author_user_id &&
    asset.reserved_parent_id === row.id && asset.upload_purpose === "widget_drawing_payload" &&
    payloadIsVisible(row, asset, user) ? row.id : null;
}

async function currentPhoto(ctx: ReaderCtx, partner: string, couple: string) {
  const photo = await senderWidgetPhoto(ctx, couple, partner);
  if (!photo) return null;
  const asset = await getByUuid(ctx, "media_assets", photo.media_asset_id);
  return asset?.encrypted_descriptor && asset.couple_id === couple && asset.owner_user_id === partner &&
    asset.upload_purpose === "widget_photo" && isUsableMediaAsset(asset) ? asset.id : null;
}

/** WidgetKit may be the last process on this phone to hear of a partner's
 * key change. An active device with the same archive can continue comparing
 * its previous previews until the app publishes a new approval. */
async function widgetApprovalPending(
  ctx: ReaderCtx, user: string, archive: string, couple: string, partner: string, period: string,
) {
  const { own, other, couple: current, epoch } = await checkedPair(ctx, user);
  if (current.id !== couple || own.archive_id !== archive || other.user_id !== partner ||
      !await canAccessCoupleContent(ctx, user, couple)) return refuseEncryption();
  const approved = epoch?.id === period ? epoch : await getByUuid(ctx, "encryption_epochs", period);
  if (!approved?.accepted_by || !approved.acceptance || approved.couple_id !== couple ||
      (approved.creator_id !== user && approved.creator_id !== partner) ||
      (approved.creator_id === user ? approved.creator_archive_id : approved.partner_archive_id) !== archive) {
    return refuseEncryption();
  }
  if (approved.id === epoch?.id) return false;
  if (!approved.ended_at || (epoch && epoch.generation <= approved.generation)) return refuseEncryption();
  await requireUnbrokenPair(ctx, approved);
  return true;
}
