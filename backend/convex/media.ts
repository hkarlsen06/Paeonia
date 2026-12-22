import { readerMutation } from "./lib/protectedReader";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { httpAction, internalMutation, internalQuery, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import type { MutationCtx } from "./_generated/server";
import { canAccessCoupleContent } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { hmacSha256Hex, sha256Hex, timingSafeEqual } from "./lib/crypto";
import { mediaLinkMessage, signMediaUrl } from "./lib/mediaLinks";
import { prePairMedia, requireTransferScope, sharePrePairMedia, transferScope } from "./lib/mediaTransfers";
import { encryptionAccount, refuseEncryption } from "./lib/encryption";
import {
  authorizedMediaReference,
  encryptedMediaExtension,
  encryptedMediaType,
  mediaDescription,
  mediaReader,
  requireMediaDescriptor,
  requireMediaReservation,
  requireMediaTransfer,
  type MediaRole,
} from "./lib/mediaEncryption";
import { getByUuid, type ReaderCtx, withUpdatedAt } from "./lib/db";
import { checkViolation, fail, uniqueViolation } from "./lib/errors";
import { isJsonObject } from "./lib/json";
import { newUuid, optionalTimestampArg, optionalUuidArg, uuidArg } from "./lib/ids";
import {
  canReadMediaAsset,
  mediaByteLimit,
  mediaExtensionMatchesType,
  mediaMimeMatchesType,
  normalizeMediaFileExtension,
  storageSha256Hex,
} from "./lib/mediaAssets";
import {
  blobIsReferenced,
  mediaAssetHasLiveReference,
  orphanCheckAfterFailedDelete,
  orphanCheckAfterUpload,
  parentHidesFile,
  queueDueOrphanedMediaAssets,
  queueOrphanedMediaAssetForDelete,
} from "./lib/mediaOrphans";
import { chainIsRunning, recordChainPage } from "./lib/cronRuns";
import { consumeRateLimit, rateLimiter } from "./lib/rateLimits";
import { isCorpseUploadPurpose, reserveCorpseUpload } from "./lib/exquisiteCorpse"; // Exquisite corpse
import { assertFirstDayDraftAllowed, firstDayDrawingPath } from "./lib/firstDay";
import { btrim } from "./lib/text";
import { addMs, nowIso } from "./lib/time";
import { updateMediaAlternative, updateMediaAlternativeArgs } from "./lib/mediaAlternatives";
import { isUsableMediaAsset } from "./lib/mediaAssetState";
import { addStoredMediaBytes, releaseStoredMediaBytes } from "./lib/mediaStorage";
import { mediaReservationStage, mediaStageOperation, retireMediaReservation } from "./lib/mediaRotation";
import { removeViewOnceMedia, saveWindowHasEnded, VIEW_ONCE_SAVE_WINDOW_MS } from "./lib/viewOnce";

type MediaAsset = Doc<"media_assets">;

const HOUR_MS = 3_600_000;
// The app takes the server's hour and uploads at once. A Convex upload URL takes any number of
// files until it runs out, and the orphan sweep can delete a file nobody finalized only once its
// reservation can no longer be finalized, so this bounds how long such files stay.
const MAX_UPLOAD_RESERVATION_MS = 2 * HOUR_MS;
const MAX_VIDEO_DURATION_MS = 180_000;
const nullableInt = v.optional(v.union(v.null(), v.number()));

export const update_accessibility_text = mutation({
  args: updateMediaAlternativeArgs,
  handler: async (ctx, args) => updateMediaAlternative(ctx, await requireUserId(ctx), args),
});

// --- Upload reservation -----------------------------------------------------

export const create_pending_media_upload = mutation({
  args: {
    ...clientOperationArgs,
    p_reserved_parent_kind: v.string(),
    p_reserved_parent_id: v.string(),
    p_upload_purpose: v.string(),
    p_media_type: v.string(),
    p_file_extension: v.string(),
    p_accessibility_text: v.optional(v.string()),
    p_couple_id: v.optional(v.union(v.null(), v.string())),
    p_upload_expires_at: v.optional(v.union(v.null(), v.string())),
    p_path_context: v.optional(v.union(v.null(), v.any())),
    /** The asset id to give the upload. A memory saved offline names its photos before they upload. */
    p_media_asset_id: v.optional(v.string()),
    p_encrypted_reservation: v.optional(v.string()),
    p_encrypted_rotation: v.optional(v.string()),
    p_support_disclosure: v.optional(v.boolean()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const requestedAssetId = optionalUuidArg(args.p_media_asset_id);
    const parentId = uuidArg(args.p_reserved_parent_id);
    const coupleArg = optionalUuidArg(args.p_couple_id);
    const reservedBy = uuidArg(args.p_client_operation_id);
    const intent = args.p_encrypted_reservation;
    const encrypted = intent !== undefined;
    const support = args.p_upload_purpose === "problem_report_screenshot";
    const disclosure = args.p_support_disclosure === true;
    if (!encrypted && args.p_encrypted_rotation !== undefined) return refuseEncryption();
    if (support && (encrypted || args.p_accessibility_text !== undefined)) return refuseEncryption();
    if (disclosure && !support) return refuseEncryption();
    if (!encrypted && !disclosure) return refuseEncryption();
    const pathContext = args.p_path_context ?? {};
    if (!isJsonObject(pathContext)) fail("23514", "path context must be an object");
    const extension = normalizeMediaFileExtension(args.p_file_extension);
    let signature: Awaited<ReturnType<typeof requireMediaReservation>> | undefined;
    if (encrypted) {
      if (!requestedAssetId || args.p_file_extension !== encryptedMediaExtension) return refuseEncryption();
      const allowed = args.p_upload_purpose === "widget_drawing_payload"
        ? [coupleArg ? "canvas_id" : "first_day_draft"]
        : args.p_reserved_parent_kind === "game_move" || args.p_reserved_parent_kind === "exquisite_corpse_part"
          ? ["game_id"] : [];
      if (Object.keys(pathContext).some((key) => !allowed.includes(key))) return refuseEncryption();
      signature = await requireMediaReservation(ctx, {
        id: requestedAssetId, owner_user_id: userId, reserved_parent_id: parentId, couple_id: coupleArg,
        reserved_by_client_operation_id: reservedBy, upload_purpose: args.p_upload_purpose, media_type: args.p_media_type,
      }, intent, args.p_encrypted_rotation);
    } else if (!mediaExtensionMatchesType(args.p_media_type, extension, args.p_upload_purpose)) {
      fail("23514", "file extension does not match media type");
    }
    const accessibilityText = args.p_accessibility_text === undefined ? undefined : await mediaDescription(
      ctx, args.p_accessibility_text, {
        userId, coupleId: coupleArg ?? null, revision: reservedBy,
        object: ["thread_message_media", "memory_media"].includes(args.p_reserved_parent_kind) ? requestedAssetId ?? parentId : parentId,
      },
    );
    if (args.p_upload_purpose === "exquisite_corpse_strip" && accessibilityText) {
      fail("23514", "a folded strip cannot carry a full drawing description");
    }
    // An account without a subscription can reserve profile photos, and the app never describes one.
    if (args.p_upload_purpose === "profile_photo" && accessibilityText) {
      fail("23514", "a profile photo cannot carry a description");
    }
    const requestedExpiry = optionalTimestampArg(args.p_upload_expires_at);
    const nowMs = Date.now();
    const expiresAt = requestedExpiry ?? new Date(nowMs + HOUR_MS).toISOString();
    if (Date.parse(expiresAt) <= nowMs + 5 * 60_000 || Date.parse(expiresAt) > nowMs + MAX_UPLOAD_RESERVATION_MS) {
      fail("23514", "upload expiration is out of range");
    }

    const stage = await mediaReservationStage(
      ctx, userId,
      toClientOperation(args, {
        kind: "create_pending_media_upload",
        scope: "media_assets",
        request: [
          "create_pending_media_upload",
          args.p_reserved_parent_kind,
          parentId,
          args.p_upload_purpose,
          args.p_media_type,
          extension,
          coupleArg ?? "",
          requestedExpiry === undefined ? "server_generated" : expiresAt,
          pathContext,
          accessibilityText ?? "",
          requestedAssetId ?? "server_generated",
          ...(encrypted ? [args.p_encrypted_reservation] : []),
          ...(disclosure ? ["support_disclosure"] : []),
        ],
      }),
      signature, {
        id: requestedAssetId, parentId, coupleId: coupleArg, kind: args.p_reserved_parent_kind,
        purpose: args.p_upload_purpose, mediaType: args.p_media_type,
      },
    );
    const stored = await runClientOperation(
      ctx, userId, stage.operation,
      async () => {
        if (stage.replaced) await retireMediaReservation(ctx, stage.replaced);
        await limitPendingUploads(ctx, userId, args.p_upload_purpose);
        if (requestedAssetId !== undefined && (await getByUuid(ctx, "media_assets", requestedAssetId))) {
          uniqueViolation("media_assets_id_unique_idx");
        }
        const assetId = requestedAssetId ?? newUuid();
        let bucket: MediaAsset["bucket"];
        let coupleId: string | undefined;
        let storagePath: string;
        const purpose = args.p_upload_purpose;
        const kind = args.p_reserved_parent_kind;
        const mediaType = args.p_media_type;
        const isVisualMedia = mediaType === "image" || mediaType === "video";

        if (purpose === "profile_photo") {
          if (kind !== "profile_photo" || parentId !== userId || mediaType !== "image" || coupleArg !== undefined) {
            fail("23514", "profile photo upload contract is invalid");
          }
          bucket = "profile-photos";
          storagePath = `${userId}/${assetId}.${extension}`;
        } else if (purpose === "problem_report_screenshot") {
          // A screenshot for a problem report (problemReports.ts). The report id is the client's, and
          // `send_problem_report` names the screenshots. Anyone signed in can report a problem.
          if (kind !== "problem_report" || mediaType !== "image" || coupleArg !== undefined) {
            fail("23514", "problem report screenshot upload contract is invalid");
          }
          bucket = "problem-reports";
          storagePath = `${userId}/${parentId}/${assetId}.${extension}`;
        } else if (["memory_photo", "voice_note", "daily_answer_media", "thread_media"].includes(purpose)) {
          if (coupleArg === undefined) fail("23514", "relationship media requires a couple id");
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          const contractOk =
            (purpose === "memory_photo" && kind === "memory_media" && isVisualMedia) ||
            (purpose === "voice_note" &&
              ["memory_media", "daily_answer_media", "thread_message_media"].includes(kind) &&
              mediaType === "voice") ||
            (purpose === "daily_answer_media" && kind === "daily_answer_media" && mediaType === "image") ||
            (purpose === "thread_media" && kind === "thread_message_media" && isVisualMedia);
          if (!contractOk) fail("23514", "relationship media upload contract is invalid");
          bucket = "couple-media";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${mediaType}/${assetId}.${extension}`;
        } else if (purpose === "story_photo") {
          if (kind !== "story" || !isVisualMedia || coupleArg === undefined) {
            fail("23514", "story upload contract is invalid");
          }
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          bucket = "couple-media";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${mediaType}/${assetId}.${extension}`;
        } else if (purpose === "letter_image") {
          // The letter id is the client's. `send_letter` names the image, and only then can anyone read it.
          if (kind !== "letter" || mediaType !== "image" || coupleArg === undefined) {
            fail("23514", "letter image upload contract is invalid");
          }
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          bucket = "couple-media";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${mediaType}/${assetId}.${extension}`;
        } else if (purpose === "guess_my_spot_photo") {
          // Guess my spot: the round id is the client's, and the round names the photo when it is sent.
          if (kind !== "guess_my_spot_round" || mediaType !== "image" || coupleArg === undefined) {
            fail("23514", "guess my spot photo upload contract is invalid");
          }
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          bucket = "couple-media";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${mediaType}/${assetId}.${extension}`;
        } else if (purpose === "widget_photo") {
          // The photo on the partner's widget. The parent id is the client's, and
          // `widgetPhotos:send_widget_photo` names the photo when it is sent.
          if (kind !== "widget_photo" || mediaType !== "image" || coupleArg === undefined) {
            fail("23514", "widget photo upload contract is invalid");
          }
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          bucket = "couple-media";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${mediaType}/${assetId}.${extension}`;
        } else if (purpose === "widget_drawing_payload" && pathContext.first_day_draft === true) {
          // The inviter's first drawing, before the couple exists (firstDay.ts).
          if (kind !== "widget_drawing_revision" || mediaType !== "drawing_payload" || coupleArg !== undefined) {
            fail("23514", "first day drawing upload contract is invalid");
          }
          await assertFirstDayDraftAllowed(ctx, userId, { entitled: true });
          bucket = "widget-drawings";
          storagePath = firstDayDrawingPath(userId, parentId, extension);
        } else if (purpose === "widget_drawing_payload") {
          if (kind !== "widget_drawing_revision" || mediaType !== "drawing_payload" || coupleArg === undefined) {
            fail("23514", "widget drawing upload contract is invalid");
          }
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          const rawCanvasId = pathContext.canvas_id;
          if (rawCanvasId === undefined || rawCanvasId === null || rawCanvasId === "") {
            fail("23514", "widget drawing uploads require a canvas id");
          }
          const canvasId = uuidArg(rawCanvasId);
          bucket = "widget-drawings";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${canvasId}/revisions/${parentId}/drawing.${extension}`;
        } else if (purpose === "game_drawing_payload") {
          if (kind !== "game_move" || mediaType !== "drawing_payload" || coupleArg === undefined) {
            fail("23514", "game drawing upload contract is invalid");
          }
          if (!(await canAccessCoupleContent(ctx, userId, coupleArg))) {
            fail("42501", "active entitled couple access is required");
          }
          const rawGameId = pathContext.game_id;
          if (rawGameId === undefined || rawGameId === null || rawGameId === "") {
            fail("23514", "game drawing uploads require a game id");
          }
          const gameId = uuidArg(rawGameId);
          const game = await getByUuid(ctx, "games", gameId);
          if (!game || game.couple_id !== coupleArg) fail("42501", "active entitled game access is required");
          // Only the round's drawer uploads its drawing. Each attempt gets its own path, so a
          // failed or expired upload never blocks the next one.
          const round = await getByUuid(ctx, "game_moves", parentId);
          if (!round || round.game_id !== gameId || round.drawer_user_id !== userId) {
            fail("42501", "only the drawer can upload this drawing");
          }
          bucket = "game-drawings";
          coupleId = coupleArg;
          storagePath = `${coupleArg}/${gameId}/rounds/${parentId}/${assetId}.${extension}`;
        } else if (isCorpseUploadPurpose(purpose)) {
          // Exquisite corpse: a part's drawing and its strip go in the game-drawings bucket.
          bucket = "game-drawings";
          coupleId = coupleArg;
          storagePath = await reserveCorpseUpload(ctx, { userId, kind, mediaType, coupleId: coupleArg, pathContext, partId: parentId, assetId, extension });
        } else if (purpose === "report_snapshot") {
          return fail("42501", "report snapshot uploads require a trusted service path");
        } else {
          return fail("23514", "upload purpose is not supported");
        }

        if (stage.replaced && (stage.replaced.bucket !== bucket || stage.replaced.storage_path !== storagePath)) {
          return refuseEncryption();
        }
        const clash = await ctx.db
          .query("media_assets")
          .withIndex("by_bucket_storage_path", (q) => q.eq("bucket", bucket).eq("storage_path", storagePath))
          .first();
        if (clash) uniqueViolation("media_assets_bucket_storage_path_unique_idx");
        const now = nowIso();
        await ctx.db.insert("media_assets", {
          id: assetId,
          owner_user_id: userId,
          accessibility_text: accessibilityText || undefined,
          couple_id: coupleId,
          reserved_parent_kind: kind as MediaAsset["reserved_parent_kind"],
          reserved_parent_id: parentId,
          reserved_by_client_operation_id: reservedBy,
          reservation_device_id: signature?.device,
          reservation_epoch_id: signature?.epoch,
          reservation_previous_epoch_id: stage.replaced?.reservation_epoch_id,
          bucket,
          storage_path: storagePath,
          media_type: mediaType as MediaAsset["media_type"],
          upload_purpose: purpose as MediaAsset["upload_purpose"],
          expected_media_type: mediaType as MediaAsset["media_type"],
          expected_bucket: bucket,
          upload_status: "pending",
          upload_expires_at: expiresAt,
          moderation_status: "visible",
          storage_delete_status: "none",
          storage_delete_attempts: 0,
          created_at: now,
          updated_at: now,
        });
        return { media_asset_id: assetId, bucket, storage_path: storagePath, upload_expires_at: expiresAt };
      },
    );
    // A replay gets a fresh upload URL, because Convex upload URLs are short lived.
    // The URL itself authorizes the upload, so re-check the live reservation and
    // couple access first: a replay skips the checks inside the operation body.
    // This is what Supabase's `can_upload_reserved_media_object` policy enforced.
    const asset = await ctx.db
      .query("media_assets")
      .withIndex("by_uuid", (q) => q.eq("id", stored.media_asset_id))
      .unique();
    if (!asset || asset.owner_user_id !== userId) {
      return fail("42501", "media upload reservation is not available");
    }
    if (signature && (asset.reservation_device_id !== signature.device ||
        asset.reservation_epoch_id !== signature.epoch || asset.reserved_by_client_operation_id !== reservedBy)) {
      return refuseEncryption();
    }
    if (asset.couple_id !== undefined && !(await canAccessCoupleContent(ctx, userId, asset.couple_id))) {
      fail("42501", "active entitled couple access is required");
    }
    if (asset.couple_id === undefined && asset.upload_purpose === "widget_drawing_payload") {
      await assertFirstDayDraftAllowed(ctx, userId, { entitled: true });
    }
    // A queued daily answer retries reserve, upload, and finalize with the same operations
    // until it is sent, so a replay must not fail for good. A finalized asset replays as is,
    // and `upload_status` tells the app to skip the upload and finalize. A reservation that
    // ran out before any upload is renewed.
    const now = nowIso();
    const live = asset.deleted_at === undefined && (asset.upload_status === "finalized" || asset.upload_status === "pending");
    const ranOut =
      asset.storage_id === undefined &&
      (asset.upload_status === "expired" || (asset.upload_status === "pending" && asset.deleted_at === undefined)) &&
      asset.upload_expires_at <= now;
    // A replay skips the client operation guard, even before the purge reaches this page.
    await assertNoPendingAccountDeletion(ctx, userId);
    if (ranOut) {
      await ctx.db.patch(
        asset._id,
        withUpdatedAt({
          upload_status: "pending" as const,
          upload_expires_at: expiresAt,
          deleted_at: undefined,
          storage_delete_status: "none" as const,
          storage_deleted_at: undefined,
        }),
      );
    } else if (!live) {
      return fail("42501", "media upload reservation is not available");
    }
    const reservation: typeof stored & { upload_status: MediaAsset["upload_status"]; upload_url?: string } = {
      ...stored,
      upload_expires_at: ranOut ? expiresAt : asset.upload_expires_at,
      upload_status: ranOut ? ("pending" as const) : asset.upload_status,
    };
    // A finalized asset has its file, so it gets no URL to upload another one.
    if (reservation.upload_status === "finalized") return [reservation];
    // Every URL costs a token, replays included, because each one takes files until it runs out, and
    // they stay in storage for hours even when nobody finalizes them.
    await consumeRateLimit(ctx, asset.upload_purpose === "profile_photo" ? "profilePhotoUpload" : "mediaUpload", userId);
    // Finalize takes the file's size from `mediaBytes`. A person past it waits before uploading, so
    // no file goes up only to be refused. A reservation carries no size, so this asks for a byte.
    if (!(await rateLimiter.check(ctx, "mediaBytes", { key: userId })).ok) fail("53300", "too many requests: mediaBytes");
    reservation.upload_url = await ctx.storage.generateUploadUrl();
    const oldBlob = stage.replaced?.storage_id;
    if (oldBlob && !(await blobIsReferenced(ctx, oldBlob)) && await ctx.db.system.get(oldBlob)) {
      await ctx.storage.delete(oldBlob);
    }
    return [reservation];
  },
});

// Reservations last an hour, and the app uploads one file at a time, so an honest phone holds a few.
const MAX_PENDING_UPLOADS = 100;

/**
 * Refuses a new reservation while the user holds `MAX_PENDING_UPLOADS` unfinished ones. A new profile
 * photo reservation deletes the earlier unfinished ones, because only the newest one is ever set.
 */
async function limitPendingUploads(ctx: MutationCtx, userId: string, purpose: string): Promise<void> {
  if (purpose === "profile_photo") {
    const earlier = await ctx.db
      .query("media_assets")
      .withIndex("by_owner_user_id_upload_status_upload_purpose", (q) =>
        q.eq("owner_user_id", userId).eq("upload_status", "pending").eq("upload_purpose", "profile_photo"),
      )
      .collect();
    for (const asset of earlier) await ctx.db.delete(asset._id);
  }
  const pending = await ctx.db
    .query("media_assets")
    .withIndex("by_owner_user_id_upload_status_upload_purpose", (q) =>
      q.eq("owner_user_id", userId).eq("upload_status", "pending"),
    )
    .take(MAX_PENDING_UPLOADS);
  if (pending.length >= MAX_PENDING_UPLOADS) fail("53300", "too many requests: pendingMediaUploads");
}

// --- Finalize ---------------------------------------------------------------

/** Lowercase content type without parameters such as `; charset=utf-8`. */
function baseContentType(contentType: string | undefined): string {
  return (contentType ?? "").split(";")[0].trim().toLowerCase();
}

export const finalize_media_upload = mutation({
  args: {
    p_media_asset_id: v.string(),
    p_reserved_by_client_operation_id: v.string(),
    ...clientOperationArgs,
    p_bucket: v.string(),
    p_storage_path: v.string(),
    p_storage_id: v.string(),
    p_reserved_parent_kind: v.string(),
    p_reserved_parent_id: v.string(),
    p_upload_purpose: v.string(),
    p_media_type: v.string(),
    p_mime_type: v.optional(v.union(v.null(), v.string())),
    p_byte_size: v.number(),
    p_sha256_hex: v.optional(v.union(v.null(), v.string())),
    p_width: nullableInt,
    p_height: nullableInt,
    p_duration_ms: nullableInt,
    p_encrypted_descriptor: v.optional(v.string()),
    p_shared_encrypted_descriptor: v.optional(v.string()),
    p_support_disclosure: v.optional(v.boolean()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (args.p_sha256_hex == null || !/^[0-9a-fA-F]{64}$/.test(args.p_sha256_hex)) {
      fail("22023", "sha256 must be a 64 character hex string");
    }
    const sha256 = args.p_sha256_hex.toLowerCase();
    const mimeType = btrim(args.p_mime_type).toLowerCase();
    const assetId = uuidArg(args.p_media_asset_id);
    const reservedBy = uuidArg(args.p_reserved_by_client_operation_id);
    const parentId = uuidArg(args.p_reserved_parent_id);
    const width = args.p_width ?? undefined;
    const height = args.p_height ?? undefined;
    const durationMs = args.p_duration_ms ?? undefined;

    // Authentication and live access run before deduplication, including after a lost response.
    const asset = await getByUuid(ctx, "media_assets", assetId);
    if (!asset) return fail("22023", "media asset was not found");
    if (asset.owner_user_id !== userId) fail("42501", "media asset is owned by another user");
    if (asset.couple_id !== undefined && !(await canAccessCoupleContent(ctx, userId, asset.couple_id))) {
      fail("42501", "active entitled couple access is required");
    }
    if (asset.couple_id === undefined && asset.upload_purpose === "widget_drawing_payload") {
      // A first day drawing: the rules from the reservation must still hold.
      await assertFirstDayDraftAllowed(ctx, userId, { entitled: true });
    }
    if (
      asset.reserved_by_client_operation_id !== reservedBy ||
      asset.bucket !== args.p_bucket ||
      asset.storage_path !== args.p_storage_path ||
      asset.reserved_parent_kind !== args.p_reserved_parent_kind ||
      asset.reserved_parent_id !== parentId ||
      asset.upload_purpose !== args.p_upload_purpose ||
      asset.expected_media_type !== args.p_media_type ||
      asset.expected_bucket !== args.p_bucket
    ) {
      fail("23514", "finalize request does not match the reserved upload");
    }
    if (asset.upload_status === "finalized" && !isUsableMediaAsset(asset)) {
      fail("42501", "media asset is not available");
    }
    const descriptor = args.p_encrypted_descriptor;
    const encrypted = descriptor !== undefined;
    const disclosure = args.p_support_disclosure === true;
    const support = asset.upload_purpose === "problem_report_screenshot";
    if (encrypted !== asset.storage_path.endsWith(".bin") || (disclosure && !support) ||
        (encrypted && support) || (!encrypted && args.p_shared_encrypted_descriptor !== undefined)) {
      return refuseEncryption();
    }
    if (encrypted) {
      if (args.p_mime_type !== encryptedMediaType || width !== undefined || height !== undefined ||
          durationMs !== undefined) return refuseEncryption();
      await requireMediaDescriptor(ctx, asset, descriptor, args.p_byte_size, sha256);
      if (args.p_shared_encrypted_descriptor !== undefined) {
        if (asset.upload_purpose !== "profile_photo") return refuseEncryption();
        await requireMediaTransfer(ctx, asset, args.p_shared_encrypted_descriptor, args.p_byte_size, sha256);
      }
    } else {
      if (!disclosure) return refuseEncryption();
      if (!(args.p_byte_size > 0) || args.p_byte_size > mediaByteLimit(args.p_media_type, args.p_upload_purpose)) {
        fail("23514", "byte size is out of range");
      }
      if (!mediaMimeMatchesType(args.p_media_type, mimeType, args.p_upload_purpose)) {
        fail("23514", "mime type does not match media type");
      }
      if (args.p_media_type === "image" && (width === undefined || height === undefined)) {
        fail("23514", "image uploads require dimensions");
      }
      if (args.p_media_type === "voice" && durationMs === undefined) {
        fail("23514", "voice uploads require duration");
      }
      if (args.p_media_type === "video") {
        if (width === undefined || height === undefined || durationMs === undefined) {
          fail("23514", "video uploads require dimensions and duration");
        }
        if (durationMs > MAX_VIDEO_DURATION_MS) fail("23514", "video is too long");
      }
    }

    const stored = await runClientOperation(
      ctx,
      userId,
      await mediaStageOperation(toClientOperation(args, {
        kind: "finalize_media_upload",
        scope: "media_assets",
        request: [
          "finalize_media_upload",
          assetId,
          reservedBy,
          args.p_bucket,
          args.p_storage_path,
          args.p_reserved_parent_kind,
          parentId,
          args.p_upload_purpose,
          args.p_media_type,
          mimeType,
          args.p_byte_size,
          sha256,
          width ?? "",
          height ?? "",
          durationMs ?? "",
          ...(encrypted ? [args.p_encrypted_descriptor, args.p_shared_encrypted_descriptor ?? ""] : []),
          ...(disclosure ? ["support_disclosure"] : []),
        ],
      }), asset.reservation_epoch_id, asset.reservation_previous_epoch_id),
      async () => {
        // The reserved object must exist. A finalized asset checks its own blob, so a retry
        // that uploaded the bytes again does not fail.
        const storageId =
          asset.upload_status === "finalized" && asset.storage_id
            ? asset.storage_id
            : ctx.db.system.normalizeId("_storage", args.p_storage_id);
        const blob = storageId ? await ctx.db.system.get(storageId) : null;
        if (!storageId || !blob) return fail("22023", "reserved storage object was not found");

        if (asset.upload_status === "finalized") {
          if (
            asset.byte_size === args.p_byte_size &&
            asset.mime_type === mimeType &&
            asset.sha256 === sha256 &&
            asset.width === width &&
            asset.height === height &&
            asset.duration_ms === durationMs &&
            asset.encrypted_descriptor === args.p_encrypted_descriptor &&
            (args.p_shared_encrypted_descriptor === undefined ||
              asset.shared_encrypted_descriptor === args.p_shared_encrypted_descriptor)
          ) {
            return {
              media_asset_id: asset.id,
              upload_status: asset.upload_status,
              upload_finalized_at: asset.upload_finalized_at!,
            };
          }
          fail("23505", "finalized media metadata cannot be changed");
        }
        if (asset.upload_status !== "pending") fail("23514", "media asset is not pending upload");
        if (asset.upload_expires_at <= nowIso()) fail("22023", "media upload reservation is expired");
        if (asset.deleted_at !== undefined || asset.storage_delete_status !== "none") {
          fail("23514", "media asset is queued for deletion");
        }

        // The bytes must be what the app described. A thrown error rolls the whole mutation back,
        // so a rejected blob cannot be deleted here. `sweep_orphan_storage` removes it later.
        if (blob.size !== args.p_byte_size) fail("23514", "byte size is out of range");
        if (baseContentType(blob.contentType) !== mimeType) fail("23514", "mime type does not match media type");
        if (storageSha256Hex(blob.sha256) !== sha256) fail("23514", "uploaded file does not match its sha256 checksum");
        const taken = await ctx.db
          .query("media_assets")
          .withIndex("by_storage_id", (q) => q.eq("storage_id", storageId))
          .first();
        if (taken) uniqueViolation("media_assets_storage_id_unique_idx");
        if ([width, height, durationMs].some((value) => value !== undefined && !(value > 0))) {
          checkViolation("media_assets", "media_assets_dimensions_check");
        }
        await consumeRateLimit(ctx, "mediaBytes", userId, blob.size);
        await addStoredMediaBytes(ctx, userId, blob.size);

        const finalizedAt = nowIso();
        await ctx.db.patch(
          asset._id,
          withUpdatedAt({
            upload_status: "finalized" as const,
            mime_type: mimeType,
            byte_size: args.p_byte_size,
            sha256,
            width,
            height,
            duration_ms: durationMs,
            encrypted_descriptor: args.p_encrypted_descriptor,
            shared_encrypted_descriptor: args.p_shared_encrypted_descriptor,
            upload_finalized_at: finalizedAt,
            orphan_check_at: orphanCheckAfterUpload(asset.upload_purpose, finalizedAt),
            storage_id: storageId,
          }),
        );
        return { media_asset_id: asset.id, upload_status: "finalized", upload_finalized_at: finalizedAt };
      },
    );
    return [stored];
  },
});

// --- Download ---------------------------------------------------------------

/**
 * A link costs a token per started MiB of its file, at most `MAX_MEDIA_LINK_COST`. A video poster
 * downloads the whole video, so without the cap 25 videos of 80 MiB would empty the bucket.
 */
const MAX_MEDIA_LINK_COST = 10;
function mediaLinkCost(byteSize: number | undefined): number {
  return Math.min(MAX_MEDIA_LINK_COST, Math.max(1, Math.ceil((byteSize ?? 0) / 1024 ** 2)));
}

// Keep the identity out of the URL. An already issued URL stops working if
// this reader replaces their keys, even before the short link lifetime ends.
async function mediaGrant(ctx: ReaderCtx, user: string, descriptor: string) {
  const reader = await encryptionAccount(ctx, user);
  if (!reader) return null;
  return sha256Hex(["media1", user, reader.archive_id, descriptor].join("."));
}

export const get_media_signed_url = readerMutation("media:get_media_signed_url", {
  args: {
    p_media_asset_id: v.string(),
    p_expires_in_seconds: nullableInt,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const expiresIn = args.p_expires_in_seconds ?? 900;
    if (!Number.isInteger(expiresIn) || expiresIn < 60 || expiresIn > 3600) {
      fail("23514", "signed URL expiration is out of range");
    }
    const asset = await getByUuid(ctx, "media_assets", uuidArg(args.p_media_asset_id));
    if (!asset || !(await canReadMediaAsset(ctx, userId, asset))) {
      return fail("42501", "media asset is not available");
    }
    const media = await authorizedMediaReference(ctx, userId, asset);
    const reader = media && {
      role: (userId === asset.owner_user_id ? "owner" : "partner") as MediaRole,
      grant: await mediaGrant(ctx, userId, media.encrypted_descriptor) ?? refuseEncryption(),
    };
    await consumeRateLimit(ctx, "mediaLink", userId, mediaLinkCost(asset.byte_size));
    const expiresAtSeconds = Math.floor(Date.now() / 1000) + expiresIn;
    return [
      {
        media_asset_id: asset.id,
        bucket: asset.bucket,
        storage_path: asset.storage_path,
        expires_in_seconds: expiresIn,
        signed_url_expires_at: new Date(expiresAtSeconds * 1000).toISOString(),
        signed_url: await signMediaUrl(asset.id, expiresAtSeconds, reader),
        ...(media ? { media } : {}),
      },
    ];
  },
});

/** Only a support screenshot the person explicitly attached to a report is stored unsealed. */
async function mayServePlaintext(ctx: ReaderCtx, asset: Doc<"media_assets">): Promise<boolean> {
  if (asset.upload_purpose !== "problem_report_screenshot") return false;
  if (asset.reserved_parent_kind !== "problem_report" || asset.couple_id !== undefined) return false;
  const screenshot = await ctx.db.query("problem_report_screenshots")
    .withIndex("by_media_asset_id", q => q.eq("media_asset_id", asset.id)).unique();
  if (!screenshot || screenshot.report_id !== asset.reserved_parent_id) return false;
  const report = await getByUuid(ctx, "problem_reports", screenshot.report_id);
  return report?.user_id === asset.owner_user_id;
}

/** What `GET /media` needs to serve an asset, or null when it cannot be served. */
export const get_media_serve_target = internalQuery({
  args: {
    media_asset_id: v.string(), reader: v.optional(v.union(v.literal("owner"), v.literal("partner"))),
    grant: v.optional(v.string()),
  },
  handler: async (ctx, args) => {
    const asset = await getByUuid(ctx, "media_assets", args.media_asset_id);
    if (
      !asset ||
      !asset.storage_id ||
      !isUsableMediaAsset(asset)
    ) {
      return null;
    }
    // A relationship that ends hides its content at once. That covers leaving, a block, a ban and a
    // deleted account, so a link signed before any of them stops working here.
    if (asset.couple_id !== undefined && (await getByUuid(ctx, "couples", asset.couple_id))?.status !== "active") {
      return null;
    }
    if (asset.encrypted_descriptor) {
      // A profile asset can outlive a relationship. Its old link cannot follow a new recipient.
      const descriptor = args.reader === "partner"
        ? asset.shared_encrypted_descriptor ?? asset.encrypted_descriptor : asset.encrypted_descriptor;
      const userId = args.reader && await mediaReader(ctx, asset, args.reader);
      if (!userId || args.grant !== await mediaGrant(ctx, userId, descriptor) ||
          !(await canReadMediaAsset(ctx, userId, asset))) return null;
    } else if (args.reader !== undefined || !(await mayServePlaintext(ctx, asset))) {
      return null;
    }
    // A link signed before a view-once message was opened stops working at the open.
    if (asset.reserved_parent_kind === "thread_message_media") {
      const viewOnce = (await getByUuid(ctx, "thread_messages", asset.reserved_parent_id))?.view_once;
      if (viewOnce === "opened" || viewOnce === "expired") return null;
    }
    return { storage_id: asset.storage_id, mime_type: asset.mime_type ?? "application/octet-stream" };
  },
});

/**
 * `GET /media?asset=&exp=&sig=`. The signature from `get_media_signed_url` is the
 * only credential, so the link works without an auth header until `exp`.
 */
export const serve_media = httpAction(async (ctx, request) => {
  const params = new URL(request.url).searchParams;
  const asset = params.get("asset") ?? "";
  const exp = params.get("exp") ?? "";
  const sig = params.get("sig") ?? "";
  const role = params.get("reader");
  if (role !== null && role !== "owner" && role !== "partner") return new Response("invalid media link", { status: 400 });
  const reader: MediaRole | undefined = role ?? undefined;
  const grant = params.get("grant") ?? undefined;
  if (reader ? !grant || !/^[0-9a-f]{64}$/.test(grant) : grant !== undefined) {
    return new Response("invalid media link", { status: 400 });
  }
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(asset) || !/^\d{1,12}$/.test(exp)) {
    return new Response("invalid media link", { status: 400 });
  }
  const secret = process.env.PAEONIA_MEDIA_URL_SECRET;
  if (!secret) return new Response("media links are not configured", { status: 500 });
  const expected = await hmacSha256Hex(secret, mediaLinkMessage(asset, exp, reader, grant));
  if (!timingSafeEqual(expected, sig.toLowerCase())) {
    return new Response("invalid media link", { status: 403 });
  }
  const expiresAtMs = Number(exp) * 1000;
  if (expiresAtMs < Date.now()) return new Response("media link expired", { status: 403 });

  const target = await ctx.runQuery(internal.media.get_media_serve_target, { media_asset_id: asset, reader, grant });
  const blob = target ? await ctx.storage.get(target.storage_id) : null;
  if (!target || !blob) return new Response("not found", { status: 404 });
  // An HTTP cache must not bypass the next access check, even on a device
  // that used an older build when this link was first opened.
  const baseHeaders: Record<string, string> = {
    "Content-Type": target.mime_type,
    "Accept-Ranges": "bytes",
    "Cache-Control": "private, no-store",
    "X-Content-Type-Options": "nosniff",
  };
  const rangeHeader = request.headers.get("range");
  if (rangeHeader) {
    const parsed = parseByteRange(rangeHeader, blob.size);
    if (parsed === "unsatisfiable") {
      return new Response(null, {
        status: 416,
        headers: { ...baseHeaders, "Content-Range": `bytes */${blob.size}` },
      });
    }
    if (parsed !== null) {
      const slice = blob.slice(parsed.start, parsed.end + 1, target.mime_type);
      return new Response(slice.stream(), {
        status: 206,
        headers: {
          ...baseHeaders,
          "Content-Length": String(parsed.end - parsed.start + 1),
          "Content-Range": `bytes ${parsed.start}-${parsed.end}/${blob.size}`,
        },
      });
    }
  }
  return new Response(blob.stream(), {
    status: 200,
    headers: {
      ...baseHeaders,
      "Content-Length": String(blob.size),
    },
  });
});

/** Parses a single HTTP `Range: bytes=start-end` header against `size`. */
function parseByteRange(
  header: string,
  size: number,
): { start: number; end: number } | "unsatisfiable" | null {
  const match = /^bytes=(\d*)-(\d*)$/i.exec(header.trim());
  if (!match) return null;
  const [, rawStart, rawEnd] = match;
  if (rawStart === "" && rawEnd === "") return null;
  if (size <= 0) return "unsatisfiable";
  if (rawStart === "") {
    const suffixLength = Number(rawEnd);
    if (!Number.isSafeInteger(suffixLength) || suffixLength <= 0) return "unsatisfiable";
    const start = Math.max(0, size - suffixLength);
    return { start, end: size - 1 };
  }
  const start = Number(rawStart);
  if (!Number.isSafeInteger(start) || start >= size) return "unsatisfiable";
  const end = rawEnd === "" ? size - 1 : Math.min(Number(rawEnd), size - 1);
  if (!Number.isSafeInteger(end) || end < start) return "unsatisfiable";
  return { start, end };
}

// --- Deletion ---------------------------------------------------------------

export const mark_media_for_deletion = mutation({
  args: { p_media_asset_id: v.string() },
  handler: async (ctx, args): Promise<boolean> => {
    const userId = await requireUserId(ctx);
    const asset = await getByUuid(ctx, "media_assets", uuidArg(args.p_media_asset_id));
    if (
      !asset ||
      asset.owner_user_id !== userId ||
      asset.bucket !== "profile-photos" ||
      asset.couple_id !== undefined ||
      asset.reserved_parent_kind !== "profile_photo" ||
      asset.storage_delete_status === "deleted" ||
      (await mediaAssetHasLiveReference(ctx, asset.id))
    ) {
      return false;
    }
    await ctx.db.patch(
      asset._id,
      withUpdatedAt({
        deleted_at: asset.deleted_at ?? nowIso(),
        storage_delete_status:
          asset.storage_delete_status === "pending" || asset.storage_delete_status === "retrying"
            ? asset.storage_delete_status
            : ("pending" as const),
        last_storage_delete_error: undefined,
      }),
    );
    return true;
  },
});

// --- Storage cleanup --------------------------------------------------------
// Replaces claim_expired_pending_uploads, claim_media_storage_deletes,
// mark_media_storage_deleted, mark_media_storage_delete_failed, and the
// cleanup-media-storage Edge Function. Convex can delete a blob inside a
// mutation, so claim, delete, and mark happen in one transaction.

const STORAGE_DELETE_RETRY_MS = 15 * 60_000;
const STORAGE_DELETE_MAX_ATTEMPTS = 5;
const CLEANUP_LIMIT = 100;
// Give uploads the longest reservation plus an hour to finish.
const ORPHAN_BLOB_MIN_AGE_MS = MAX_UPLOAD_RESERVATION_MS + HOUR_MS;
const ORPHAN_BLOB_WINDOW_MS = 24 * HOUR_MS;
// The first transaction runs both scans. An unattached asset takes 18 index
// reads and a blob up to six. Even 64 full export parts (3,000 UUIDs each)
// leave over half the 16 MiB read budget for asset checks and metadata.
const ORPHAN_ASSET_PAGE = 32;
const ORPHAN_BLOB_PAGE = 64;
// A page deletes up to `limit` blobs, and back-to-back pages can reach the server's write rate limit.
const BLOB_PAGE_GAP_MS = 1000;

function sweepPageSize(limit: number, maximum: number): number {
  // Keep the old queue's accepted range even though a page may be smaller.
  if (!Number.isInteger(limit) || limit < 1 || limit > 1000) fail("23514", "orphaned media queue limit is out of range");
  return Math.min(limit, maximum);
}

/** Port of `claim_expired_pending_uploads`. A pending upload has no blob attached, so it is marked deleted directly. */
export async function expirePendingUploads(ctx: MutationCtx, now: string, limit: number): Promise<number> {
  if (!Number.isInteger(limit) || limit < 1 || limit > 500) fail("23514", "pending upload claim limit is out of range");
  const expired = await ctx.db
    .query("media_assets")
    .withIndex("by_upload_status_upload_expires_at", (q) => q.eq("upload_status", "pending").lte("upload_expires_at", now))
    .take(limit);
  for (const asset of expired) {
    // A reservation queued for deletion and deleted before it ran out leaves the pending range too,
    // or rows like it would fill every page and stop expiry for everyone.
    await ctx.db.patch(
      asset._id,
      withUpdatedAt(
        asset.storage_delete_status === "deleted"
          ? { upload_status: "expired" as const }
          : {
              upload_status: "expired" as const,
              deleted_at: asset.deleted_at ?? now,
              storage_delete_status: "deleted" as const,
              storage_deleted_at: now,
              storage_delete_attempts: asset.storage_delete_attempts + 1,
              last_storage_delete_error: undefined,
            },
      ),
    );
  }
  return expired.length;
}

// A queued daily answer replays its reservation for as long as its client operation lives (30 days
// in `retention.ts`), and the replay renews an expired one. After that the row is only weight.
const EXPIRED_RESERVATION_KEEP_MS = 31 * 24 * HOUR_MS;

/** Deletes reservations that expired before any upload, once no replay can renew them. */
async function deleteOldExpiredReservations(ctx: MutationCtx, now: string, limit: number): Promise<number> {
  const old = await ctx.db
    .query("media_assets")
    .withIndex("by_upload_status_upload_expires_at", (q) =>
      q.eq("upload_status", "expired").lte("upload_expires_at", addMs(now, -EXPIRED_RESERVATION_KEEP_MS)),
    )
    .take(limit);
  for (const asset of old) await ctx.db.delete(asset._id);
  return old.length;
}

/**
 * Port of `claim_media_storage_deletes` plus the Edge Function loop. Deletes the
 * blob of every queued asset that nothing live references. A `pending` asset starts
 * a round of `maxAttempts` tries, `retryAfterMs` apart, and `storage_delete_attempts`
 * counts the tries of that round. A round that runs out, or an asset something still shows, is
 * left `failed`, and `sweep_orphan_storage` looks at it again 6 hours later.
 */
export async function deleteQueuedMediaStorage(
  ctx: MutationCtx,
  options: { now: string; limit: number; retryAfterMs: number; maxAttempts: number },
): Promise<{ claimed: number; deleted: number; failed: number }> {
  const { now, limit, retryAfterMs, maxAttempts } = options;
  if (!Number.isInteger(limit) || limit < 1 || limit > 500) fail("23514", "storage delete claim limit is out of range");
  if (!Number.isInteger(maxAttempts) || maxAttempts < 1 || maxAttempts > 25) {
    fail("23514", "storage delete max attempts is out of range");
  }
  const retryBefore = addMs(now, -retryAfterMs);
  const picked: MediaAsset[] = [];
  for (const status of ["pending", "retrying"] as const) {
    // A retrying row waits `retryAfterMs` from its last update, and the index is ordered by that update.
    const queued = await ctx.db
      .query("media_assets")
      .withIndex("by_storage_delete_status_updated_at", (q) =>
        status === "retrying"
          ? q.eq("storage_delete_status", status).lte("updated_at", retryBefore)
          : q.eq("storage_delete_status", status),
      )
      .take(limit);
    for (const asset of queued) {
      if (picked.length >= limit) break;
      // A row that can never be deleted leaves the queue, so the next run reads fresh rows.
      const spent = status === "retrying" && asset.storage_delete_attempts >= maxAttempts;
      if (spent || (await mediaAssetHasLiveReference(ctx, asset.id))) {
        await ctx.db.patch(
          asset._id,
          withUpdatedAt({
            storage_delete_status: "failed" as const,
            last_storage_delete_error: spent ? "storage delete attempts used up" : "media is still in use",
            orphan_check_at: orphanCheckAfterFailedDelete(now),
          }),
        );
        continue;
      }
      picked.push(asset);
    }
  }

  let deleted = 0;
  let failed = 0;
  for (const asset of picked) {
    const attempts = asset.storage_delete_status === "pending" ? 1 : asset.storage_delete_attempts + 1;
    try {
      if (asset.storage_id && (await ctx.db.system.get(asset.storage_id))) {
        await ctx.storage.delete(asset.storage_id);
      }
      await releaseStoredMediaBytes(ctx, asset);
      // Profile photos and first day drawings belong to no couple, so nothing else ever deletes their
      // rows, and an account without a subscription can make them. Nothing references the asset now.
      if (asset.couple_id === undefined) {
        await ctx.db.delete(asset._id);
        deleted += 1;
        continue;
      }
      await ctx.db.patch(
        asset._id,
        withUpdatedAt({
          // A reservation deleted before its upload must leave the pending range of the expiry index.
          upload_status: asset.upload_status === "pending" ? ("expired" as const) : asset.upload_status,
          deleted_at: asset.deleted_at ?? now,
          storage_delete_status: "deleted" as const,
          storage_deleted_at: now,
          storage_delete_attempts: attempts,
          last_storage_delete_error: undefined,
          orphan_check_at: undefined,
          storage_id: undefined,
        }),
      );
      deleted += 1;
    } catch (error) {
      failed += 1;
      const message = (error instanceof Error ? error.message : String(error)).slice(0, 4000);
      await ctx.db.patch(
        asset._id,
        withUpdatedAt({
          storage_delete_status: attempts >= maxAttempts ? ("failed" as const) : ("retrying" as const),
          storage_delete_attempts: attempts,
          last_storage_delete_error: message === "" ? undefined : message,
          ...(attempts >= maxAttempts ? { orphan_check_at: orphanCheckAfterFailedDelete(now) } : {}),
        }),
      );
    }
  }
  return { claimed: picked.length, deleted, failed };
}

/**
 * Removes one page of unclaimed uploads created in [windowStart, windowEnd).
 * Old continuations use the original 24-hour window and may ask for larger
 * pages than fit alongside the reference checks.
 */
export async function sweepOrphanStorage(
  ctx: MutationCtx,
  windowEnd: number,
  limit: number,
  cursor: string | null,
  windowStart = windowEnd - ORPHAN_BLOB_WINDOW_MS,
): Promise<{ removed: number; continueCursor: string | null }> {
  const page = await ctx.db.system
    .query("_storage")
    .withIndex("by_creation_time", (q) =>
      q.gte("_creationTime", windowStart).lt("_creationTime", windowEnd),
    )
    .paginate({ cursor, numItems: sweepPageSize(limit, ORPHAN_BLOB_PAGE), maximumBytesRead: 1 << 20 });
  let removed = 0;
  for (const blob of page.page) {
    if (await blobIsReferenced(ctx, blob._id)) continue;
    await ctx.storage.delete(blob._id);
    removed += 1;
  }
  return { removed, continueCursor: page.isDone ? null : page.continueCursor };
}

// Keep both bounds fixed while paging. Advance only with the last page, so
// a failed chain leaves the same starting point for the next cron tick.
async function scanUnclaimedBlobs(
  ctx: MutationCtx, windowEnd: number, limit: number, cursor: string | null, start?: number,
): Promise<number> {
  const progress = await ctx.db.query("media_sweep_progress").unique();
  // Start at the oldest file until a scan finishes. Pre-upgrade cursors
  // have no start bound and cannot advance the checkpoint.
  const checkpoint = progress?.scan_from ?? 0;
  const from = cursor === null ? Math.min(windowEnd - ORPHAN_BLOB_WINDOW_MS, checkpoint) : start;
  const page = await sweepOrphanStorage(ctx, windowEnd, limit, cursor, from);
  if (page.continueCursor !== null) {
    const next = await ctx.scheduler.runAfter(BLOB_PAGE_GAP_MS, internal.media.sweep_orphan_blobs, {
      window_start: from, window_end: windowEnd, limit, cursor: page.continueCursor,
    });
    await recordChainPage(ctx, "orphan_blob_sweep", next);
  } else if (from !== undefined && from <= checkpoint && checkpoint < windowEnd) {
    if (progress) await ctx.db.patch(progress._id, { scan_from: windowEnd });
    else await ctx.db.insert("media_sweep_progress", { scan_from: windowEnd });
  }
  return page.removed;
}

/** The 5 minute job. Expires stale reservations, then deletes queued blobs. */
export const cleanup_media_storage = internalMutation({
  args: {
    limit: v.optional(v.number()),
    max_attempts: v.optional(v.number()),
    retry_after_ms: v.optional(v.number()),
  },
  handler: async (ctx, args) => {
    const now = nowIso();
    const limit = args.limit ?? CLEANUP_LIMIT;
    const expired = await expirePendingUploads(ctx, now, limit);
    if (expired === limit && !(await chainIsRunning(ctx, "pending_upload_expiry"))) {
      await recordChainPage(ctx, "pending_upload_expiry", await ctx.scheduler.runAfter(BLOB_PAGE_GAP_MS, internal.media.expire_pending_uploads, { limit }));
    }
    const storage = await deleteQueuedMediaStorage(ctx, {
      now,
      limit,
      retryAfterMs: args.retry_after_ms ?? STORAGE_DELETE_RETRY_MS,
      maxAttempts: args.max_attempts ?? STORAGE_DELETE_MAX_ATTEMPTS,
    });
    const removed = await deleteOldExpiredReservations(ctx, now, limit);
    return { expired, ...storage, removed };
  },
});

/** The next page of reservations that ran out, while a full page came back, so a backlog clears before the next cron run. */
export const expire_pending_uploads = internalMutation({
  args: { limit: v.number() },
  handler: async (ctx, args) => {
    const expired = await expirePendingUploads(ctx, nowIso(), args.limit);
    if (expired === args.limit) {
      await recordChainPage(ctx, "pending_upload_expiry", await ctx.scheduler.runAfter(BLOB_PAGE_GAP_MS, internal.media.expire_pending_uploads, args));
    }
    return expired;
  },
});

/**
 * The 6 hour job. Queues the assets whose orphan check has come (`queueDueOrphanedMediaAssets`), one
 * page per run, and schedules the next page while a full one came back. The first page also
 * deletes the first page of unreferenced blobs and starts `sweep_orphan_blobs` on the rest.
 * `blobs` counts the first page only.
 */
export const sweep_orphan_storage = internalMutation({
  args: { limit: v.optional(v.number()), continued: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    // The cron starts a chain only when the last one finished, so a slow chain never runs twice.
    if (!args.continued && (await chainIsRunning(ctx, "orphan_asset_sweep"))) return { queued: 0, blobs: 0 };
    const limit = args.limit ?? ORPHAN_BLOB_PAGE;
    const { queued, more } = await queueDueOrphanedMediaAssets(ctx, sweepPageSize(limit, ORPHAN_ASSET_PAGE));
    if (more) {
      const next = await ctx.scheduler.runAfter(BLOB_PAGE_GAP_MS, internal.media.sweep_orphan_storage, {
        limit: args.limit,
        continued: true,
      });
      await recordChainPage(ctx, "orphan_asset_sweep", next);
    }
    if (args.continued || (await chainIsRunning(ctx, "orphan_blob_sweep"))) return { queued, blobs: 0 };
    const windowEnd = Date.now() - ORPHAN_BLOB_MIN_AGE_MS;
    const blobs = await scanUnclaimedBlobs(ctx, windowEnd, limit, null);
    return { queued, blobs };
  },
});

/** Continue the exact range selected by the first page. */
export const sweep_orphan_blobs = internalMutation({
  args: { window_start: v.optional(v.number()), window_end: v.number(), limit: v.number(), cursor: v.string() },
  handler: async (ctx, args) => scanUnclaimedBlobs(ctx, args.window_end, args.limit, args.cursor, args.window_start),
});

/**
 * One page of the check `accountDeletion:requeue_after_restore` starts. A deleted memory, a deleted
 * chat and a withdrawn private topic queue their files in scheduled pages, and an opened view-once
 * message loses its file ten minutes later. A restore drops those jobs, and the sweeps above never
 * look at the files again. So this asks about every file once whether anything still shows it.
 */
export const recheck_files_after_restore = internalMutation({
  args: { cursor: v.union(v.null(), v.string()), queued: v.number() },
  handler: async (ctx, args) => {
    const page = await ctx.db.query("media_assets").paginate({ cursor: args.cursor, numItems: ORPHAN_ASSET_PAGE });
    let queued = args.queued;
    for (const asset of page.page) {
      if (asset.storage_delete_status !== "none" && asset.storage_delete_status !== "failed") continue;
      if (asset.reserved_parent_kind === "thread_message_media") {
        await resumeViewOnceRemoval(ctx, asset.reserved_parent_id);
      }
      // A phone may still attach an upload in its grace, and the sweep asks when that ends.
      if (asset.orphan_check_at !== undefined && !(await parentHidesFile(ctx, asset))) continue;
      if (await queueOrphanedMediaAssetForDelete(ctx, asset.id)) queued += 1;
    }
    if (page.isDone) console.log("recheck_files_after_restore finished", { queued });
    else {
      await ctx.scheduler.runAfter(BLOB_PAGE_GAP_MS, internal.media.recheck_files_after_restore, {
        cursor: page.continueCursor, queued,
      });
    }
  },
});

/** Does what a lost `finish_view_once` would have, at once or when the message's save window ends. */
async function resumeViewOnceRemoval(ctx: MutationCtx, messageId: string): Promise<void> {
  const message = await getByUuid(ctx, "thread_messages", messageId);
  if (message?.view_once !== "opened") return;
  if (saveWindowHasEnded(message, nowIso())) await removeViewOnceMedia(ctx, message.id);
  else await ctx.scheduler.runAfter(VIEW_ONCE_SAVE_WINDOW_MS, internal.viewOnce.finish_view_once, { message_id: message.id });
}

/** The trusted owner device grants a verified partner access to these personal files. */
export const list_pre_pair_media = query({
  args: { ...transferScope, p_cursor: v.optional(v.string()) },
  handler: async (ctx, args) => {
    const scope = await requireTransferScope(ctx, await requireUserId(ctx), args);
    return await prePairMedia(ctx, scope, args.p_cursor ?? null);
  },
});

export const share_pre_pair_media = mutation({
  args: {
    ...transferScope, p_media_asset_id: v.string(), p_shared_descriptor: v.string(),
    p_bounds: v.optional(v.object({ sealed: v.string(), accessibilityText: v.optional(v.string()) })),
  },
  handler: async (ctx, args) => {
    const scope = await requireTransferScope(ctx, await requireUserId(ctx), args);
    await sharePrePairMedia(ctx, scope, args);
  },
});
