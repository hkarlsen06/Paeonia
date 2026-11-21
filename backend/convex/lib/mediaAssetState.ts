import type { Doc } from "../_generated/dataModel";

/**
 * The longest description of a photo or video, or transcript of a voice message, in code points.
 * A voice message lasts at most a minute, about 1,000 characters spoken fast, and a memory of 500
 * photos with the longest descriptions in a four-byte script then holds about 4 MiB, which
 * `get_memories` reads in one call. The app stops at the same number (`PhotoDescription.maximumLength`).
 */
export const MEDIA_DESCRIPTION_MAX_LENGTH = 2000;

type AssetLifecycle = Pick<Doc<"media_assets">, "upload_status" | "storage_delete_status" | "moderation_status" | "deleted_at">;

/**
 * The upload finished, nothing queued it for deletion, moderation shows it, and nobody deleted it.
 * Every read and every serve of an asset goes through this one check.
 */
export function isUsableMediaAsset(asset: AssetLifecycle): boolean {
  return (
    asset.upload_status === "finalized" &&
    asset.storage_delete_status === "none" &&
    asset.moderation_status === "visible" &&
    asset.deleted_at === undefined
  );
}
