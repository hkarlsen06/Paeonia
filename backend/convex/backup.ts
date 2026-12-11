import { paginationOptsValidator } from "convex/server";
import type { Id } from "./_generated/dataModel";
import { internalQuery, type QueryCtx } from "./_generated/server";
import { blobHoldsContent, profileShowsPhoto } from "./lib/mediaOrphans";

/**
 * True when the backup keeps the file. A profile photo counts only while a profile shows it, because
 * an account without a subscription can upload them, and one nobody shows is deleted within a day.
 * A "Download my data" zip is left out. It repackages files the backup already holds under a new
 * hash, so three a day from someone with many videos would fill the backup, and after a restore the
 * person asks for a new one.
 */
async function isBackedUp(ctx: QueryCtx, storageId: Id<"_storage">): Promise<boolean> {
  const asset = await ctx.db.query("media_assets").withIndex("by_storage_id", (q) => q.eq("storage_id", storageId)).first();
  if (asset?.upload_purpose === "profile_photo") return await profileShowsPhoto(ctx, asset.id);
  return await blobHoldsContent(ctx, storageId);
}

/**
 * Lists stored files for the nightly backup on down-south (`/srv/backup/paeonia-backup.sh`). Its
 * export leaves files out, and this list goes into the export as `_storage/documents.jsonl`, in the
 * shape a full export writes there. `internalId` is the id in the file's `/api/storage/` URL, which
 * the script downloads a file from the first time it sees its sha256. A file that nothing holds,
 * such as an upload nobody finalized, is left out, so an upload URL cannot fill the backup disk.
 * A page can hold fewer files than asked for, and the script pages until `isDone`.
 */
export const list_stored_files = internalQuery({
  args: { paginationOpts: paginationOptsValidator },
  handler: async (ctx, { paginationOpts }) => {
    const result = await ctx.db.system.query("_storage").paginate(paginationOpts);
    const kept = [];
    for (const file of result.page) {
      if (await isBackedUp(ctx, file._id)) kept.push(file);
    }
    const page = await Promise.all(
      kept.map(async (file) => {
        const url = await ctx.storage.getUrl(file._id);
        if (url === null) throw new Error(`No URL for stored file ${file._id}`);
        return { ...file, internalId: new URL(url).pathname.split("/").pop() };
      }),
    );
    return { ...result, page };
  },
});
