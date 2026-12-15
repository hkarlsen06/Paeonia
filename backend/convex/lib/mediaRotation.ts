import type { Doc } from "../_generated/dataModel";
import { isLegacyReceipt, type ClientOperationInput } from "./clientOperations";
import { sha256Hex } from "./crypto";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./db";
import { refuseEncryption } from "./encryption";
import { fail } from "./errors";
import { uuidArg } from "./ids";
import { isJsonObject } from "./json";
import type { requireMediaReservation } from "./mediaEncryption";
import { mediaAssetHasReference } from "./mediaOrphans";
import { releaseStoredMediaBytes } from "./mediaStorage";
import { requireContinuousMembership } from "./operationReceipts";

type Asset = Doc<"media_assets">;
type Reservation = Awaited<ReturnType<typeof requireMediaReservation>>;

/** The wire ids and the parent attachment never change. Only a freshly
 * authorized replacement gets a separate ledger entry for each upload step. */
export async function mediaStageOperation<T extends { client_operation_id: string }>(
  operation: T, epoch: string | undefined, previousEpoch: string | undefined,
): Promise<T> {
  if (!previousEpoch) return operation;
  if (!epoch) return refuseEncryption();
  const digest = await sha256Hex(`media-retry-v1:${operation.client_operation_id}:${epoch}`);
  return { ...operation, client_operation_id: uuidArg(digest.slice(0, 32)) };
}

/** Check the old receipt independently of the new upload. A crash between
 * re-sealing locally and sending the reservation may leave only the server
 * with the original epoch. Return its public id only to the current signer. */
export async function mediaReservationStage(
  ctx: ReaderCtx, userId: string, operation: ClientOperationInput, reservation: Reservation | undefined,
  target: { id?: string; parentId: string; coupleId?: string; kind: string; purpose: string; mediaType: string },
) {
  if (!reservation?.epoch || !target.id || !target.coupleId) return { operation };
  const { epoch, previousEpoch } = reservation;
  if (previousEpoch) await requireContinuousMembership(ctx, userId, target.coupleId, previousEpoch);
  const asset = await getByUuid(ctx, "media_assets", target.id);
  if (!asset) return { operation };
  if (!asset.reservation_epoch_id || !asset.reservation_device_id || asset.owner_user_id !== userId ||
      asset.couple_id !== target.coupleId || asset.reserved_parent_id !== target.parentId ||
      asset.reserved_parent_kind !== target.kind || asset.upload_purpose !== target.purpose ||
      asset.media_type !== target.mediaType || asset.reserved_by_client_operation_id !== operation.client_operation_id ||
      !asset.storage_path.endsWith(".bin")) return refuseEncryption();
  if (asset.reservation_epoch_id === epoch) {
    if (asset.reservation_device_id !== reservation.device) return refuseEncryption();
    return { operation: await mediaStageOperation(operation, epoch, asset.reservation_previous_epoch_id) };
  }
  if (asset.reservation_epoch_id !== previousEpoch) {
    await requireContinuousMembership(ctx, userId, target.coupleId, asset.reservation_epoch_id);
    return fail("42501", `media upload requires rotation from ${asset.reservation_epoch_id}`);
  }
  const prior = await mediaStageOperation(operation, previousEpoch, asset.reservation_previous_epoch_id);
  const receipt = await ctx.db.query("client_operations")
    .withIndex("by_user_id_client_operation_id", q => q.eq("user_id", userId)
      .eq("client_operation_id", prior.client_operation_id)).unique();
  if (!receipt || isLegacyReceipt(receipt) || receipt.operation_kind !== operation.operation_kind ||
      receipt.status !== "succeeded" || !isJsonObject(receipt.stored_response) ||
      receipt.stored_response.media_asset_id !== asset.id || receipt.stored_response.bucket !== asset.bucket ||
      receipt.stored_response.storage_path !== asset.storage_path ||
      receipt.client_id !== operation.client_id || receipt.client_sequence !== operation.client_sequence ||
      receipt.local_created_at !== operation.local_created_at) return refuseEncryption();
  return { operation: await mediaStageOperation(operation, epoch, previousEpoch), replaced: asset };
}

/** Called inside the reservation transaction. The normal path validates
 * purpose, path, limits and audience again before inserting a new row. */
export async function retireMediaReservation(ctx: WriterCtx, asset: Asset) {
  const expired = asset.upload_status === "expired" && !asset.storage_id && !asset.upload_finalized_at;
  if (!expired && (asset.deleted_at || asset.storage_delete_status !== "none" ||
      (asset.upload_status !== "pending" && asset.upload_status !== "finalized"))) return refuseEncryption();
  if (asset.moderation_status !== "visible" || asset.shared_encrypted_descriptor ||
      (asset.upload_status === "finalized" && (!asset.encrypted_descriptor || !asset.storage_id)) ||
      await mediaAssetHasReference(ctx, asset.id, "all")) return refuseEncryption();
  await releaseStoredMediaBytes(ctx, asset);
  await ctx.db.delete(asset._id);
}
