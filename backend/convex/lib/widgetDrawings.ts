import { v } from "convex/values";
import type { Doc } from "../_generated/dataModel";
import { getOrCreateCoupleDayAt } from "./coupleDays";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { fail } from "./errors";
import { newUuid, timestampArg } from "./ids";
import { isJsonObject, jsonbByteLength } from "./json";
import { enqueuePartnerNotification, enqueueWidgetPushForUser, enqueueWidgetUpdateAlert } from "./notifications";
import { applyCoupleActivity } from "./streaks";
import { btrim, btrimToNull, charLength } from "./text";
import { nowIso } from "./time";
import { isUsableMediaAsset } from "./mediaAssetState";
import { encryptionRequired, refuseEncryption, requireSealed } from "./encryption";
import { mediaDescription, requireMediaProtection, validEncryptedMediaLength } from "./mediaEncryption";

/**
 * Widget drawing revisions: the payload checks, the canvas, and the revision insert with its
 * side effects. `widget:submit_widget_drawing_revision` and the first day drafts share them.
 */

export const MAX_WIDGET_PAYLOAD_BYTES = 2_097_152;

export function validWidgetPayloadLength(bytes: number, encrypted: boolean) {
  return encrypted ? validEncryptedMediaLength(bytes, MAX_WIDGET_PAYLOAD_BYTES) :
    Number.isSafeInteger(bytes) && bytes > 0 && bytes <= MAX_WIDGET_PAYLOAD_BYTES;
}
/** The largest canvas the app draws on, in points. */
const MAX_CANVAS_SIDE = 4096;
const nullableInt = v.optional(v.union(v.null(), v.number()));

/** The payload description the app sends with a drawing. */
export const widgetDrawingPayloadArgs = {
  p_payload_media_asset_id: v.string(),
  p_payload_bytes: v.number(),
  p_uncompressed_bytes: nullableInt,
  p_compression: v.optional(v.union(v.null(), v.string())),
  p_stroke_count: nullableInt,
  p_point_count: nullableInt,
  p_bounds: v.optional(v.any()),
  p_sha256_hex: v.string(),
  p_client_decode_validated_at: v.string(),
  p_client_renderer_version: v.string(),
  p_client_validation_version: v.string(),
};

export type WidgetDrawingPayload = {
  payloadBytes: number;
  uncompressedBytes: number;
  compression: "none" | "gzip";
  strokeCount: number | undefined;
  pointCount: number | undefined;
  bounds: unknown;
  sha256: string;
  validatedAt: string;
  rendererVersion: string;
  validationVersion: string;
};

/** Checks and normalizes the payload description. */
export function parseWidgetDrawingPayload(args: {
  p_payload_bytes: number;
  p_uncompressed_bytes?: number | null;
  p_compression?: string | null;
  p_stroke_count?: number | null;
  p_point_count?: number | null;
  p_bounds?: unknown;
  p_sha256_hex: string;
  p_client_decode_validated_at: string;
  p_client_renderer_version: string;
  p_client_validation_version: string;
}): WidgetDrawingPayload {
  const compression = btrim(args.p_compression ?? "none").toLowerCase();
  if (compression !== "none" && compression !== "gzip") {
    fail("23514", "widget drawing compression is not supported");
  }
  const payloadBytes = args.p_payload_bytes;
  const bounds = args.p_bounds ?? undefined;
  const encrypted = isJsonObject(bounds) && typeof bounds.sealed === "string";
  if (!validWidgetPayloadLength(payloadBytes, encrypted)) {
    fail("23514", "widget drawing payload bytes are out of range");
  }
  const uncompressedBytes = args.p_uncompressed_bytes ?? payloadBytes;
  if (!validWidgetPayloadLength(uncompressedBytes, encrypted)) {
    fail("23514", "widget drawing uncompressed bytes are out of range");
  }
  if (
    (compression === "none" && uncompressedBytes !== payloadBytes) ||
    (compression === "gzip" && uncompressedBytes < payloadBytes)
  ) {
    fail("23514", "widget drawing compression metadata is invalid");
  }
  const strokeCount = args.p_stroke_count ?? undefined;
  if (strokeCount !== undefined && (strokeCount < 0 || strokeCount > 5000)) {
    fail("23514", "widget drawing stroke count is out of range");
  }
  const pointCount = args.p_point_count ?? undefined;
  if (pointCount !== undefined && (pointCount < 0 || pointCount > 200000)) {
    fail("23514", "widget drawing point count is out of range");
  }
  if (bounds !== undefined && (!isJsonObject(bounds) || jsonbByteLength(bounds) > 8192)) {
    fail("23514", "widget drawing bounds metadata is invalid");
  }
  if (!encrypted && isJsonObject(bounds) && bounds.accessibilityText !== undefined &&
      (typeof bounds.accessibilityText !== "string" || charLength(bounds.accessibilityText) > 500 ||
        bounds.accessibilityText.trimStart().startsWith("p1."))) {
    fail("23514", "widget drawing description is invalid");
  }
  // The partner's phone and widget draw the payload into a bitmap of this side squared.
  if (isJsonObject(bounds) && bounds.canvasSide !== undefined &&
      (typeof bounds.canvasSide !== "number" || !(bounds.canvasSide >= 1 && bounds.canvasSide <= MAX_CANVAS_SIDE))) {
    fail("23514", "widget drawing canvas size is invalid");
  }
  if (!/^[0-9a-fA-F]{64}$/.test(args.p_sha256_hex)) {
    fail("22023", "widget drawing sha256 must be a 64 character hex string");
  }
  const rendererVersion = btrimToNull(args.p_client_renderer_version);
  const validationVersion = btrimToNull(args.p_client_validation_version);
  if (
    rendererVersion === null ||
    charLength(rendererVersion) > 80 ||
    validationVersion === null ||
    charLength(validationVersion) > 80
  ) {
    return fail("23514", "widget drawing client validation metadata is invalid");
  }
  const validatedAt = timestampArg(args.p_client_decode_validated_at);
  if (Date.parse(validatedAt) > Date.now() + 5 * 60_000) {
    fail("23514", "widget drawing client decode validation timestamp is invalid");
  }
  return {
    payloadBytes,
    uncompressedBytes,
    compression,
    strokeCount,
    pointCount,
    bounds,
    sha256: args.p_sha256_hex.toLowerCase(),
    validatedAt,
    rendererVersion,
    validationVersion,
  };
}

/** The immutable geometry, counts and mutable alternative have separate signatures.
 * A pre-pair drawing is private until its owner rewraps both for a verified pair. */
export async function requireWidgetBounds(
  ctx: ReaderCtx, asset: Doc<"media_assets">, bounds: unknown, revision: string,
) {
  if (!isJsonObject(bounds) || typeof bounds.sealed !== "string" ||
      Object.keys(bounds).some((key) => key !== "sealed" && key !== "accessibilityText")) {
    return refuseEncryption();
  }
  const userId = asset.owner_user_id;
  const coupleId = asset.couple_id ?? null;
  await requireSealed(ctx, bounds.sealed, {
    userId, coupleId, object: asset.id, revision: asset.id, maxBytes: 512,
    kind: coupleId ? "widget_bounds" : "widget_draft_bounds", audience: coupleId ? "s" : "p",
  });
  if (bounds.accessibilityText !== undefined) {
    if (typeof bounds.accessibilityText !== "string") return refuseEncryption();
    await mediaDescription(ctx, bounds.accessibilityText, {
      userId, coupleId, object: asset.reserved_parent_id, revision, encrypted: true, maximum: 500,
    });
  }
}

export async function requireWidgetProtection(
  ctx: ReaderCtx, userId: string, assetId: string, payload: WidgetDrawingPayload, revision: string,
) {
  const encrypted = isJsonObject(payload.bounds) && payload.bounds.sealed !== undefined;
  if (!encrypted && !(await encryptionRequired(ctx, userId))) return;
  const asset = await getByUuid(ctx, "media_assets", assetId);
  if (!asset || !asset.encrypted_descriptor || asset.upload_purpose !== "widget_drawing_payload" ||
      asset.owner_user_id !== userId || !isUsableMediaAsset(asset) || payload.compression !== "none" ||
      payload.strokeCount !== undefined || payload.pointCount !== undefined ||
      payload.rendererVersion !== "1" || payload.validationVersion !== "1" ||
      payload.sha256 !== asset.sha256 || payload.payloadBytes !== asset.byte_size) return refuseEncryption();
  await requireMediaProtection(ctx, userId, asset);
  await requireWidgetBounds(ctx, asset, payload.bounds, revision);
}

/** The values the request hash of a drawing write covers, in a fixed order. */
export function widgetDrawingPayloadHashFields(payload: WidgetDrawingPayload): unknown[] {
  return [
    payload.payloadBytes,
    payload.uncompressedBytes,
    payload.compression,
    payload.strokeCount ?? "",
    payload.pointCount ?? "",
    payload.bounds ?? "",
    payload.sha256,
    payload.validatedAt,
    payload.rendererVersion,
    payload.validationVersion,
  ];
}

/** Whether `asset` is a finalized drawing upload by `ownerUserId` at `storagePath` that matches `payload`. */
export function isUsableWidgetPayloadAsset(
  asset: Doc<"media_assets">,
  expected: { ownerUserId: string; coupleId: string | undefined; storagePath: string; payload: WidgetDrawingPayload },
): boolean {
  return (
    asset.owner_user_id === expected.ownerUserId &&
    asset.couple_id === expected.coupleId &&
    asset.reserved_parent_kind === "widget_drawing_revision" &&
    asset.bucket === "widget-drawings" &&
    asset.storage_path === expected.storagePath &&
    asset.media_type === "drawing_payload" &&
    asset.upload_purpose === "widget_drawing_payload" &&
    asset.expected_media_type === "drawing_payload" &&
    asset.expected_bucket === "widget-drawings" &&
    isUsableMediaAsset(asset) &&
    asset.upload_finalized_at !== undefined &&
    asset.byte_size === expected.payload.payloadBytes &&
    validWidgetPayloadLength(asset.byte_size, !!asset.encrypted_descriptor) &&
    ["application/octet-stream", "application/x-pkdrawing"].includes(asset.mime_type ?? "") &&
    asset.sha256 === expected.payload.sha256
  );
}

/** Port of `assert_widget_canvas_couple_allowed`. */
async function assertWidgetCanvasCoupleAllowed(ctx: ReaderCtx, coupleId: string): Promise<void> {
  const couple = await getByUuid(ctx, "couples", coupleId);
  if (!couple || couple.status !== "active") fail("23514", "widget canvas requires an active couple");
}

/** Port of `assert_widget_canvas_active_revision_allowed`. */
async function assertWidgetCanvasActiveRevisionAllowed(
  ctx: ReaderCtx,
  canvasId: string,
  activeRevisionId: string,
): Promise<void> {
  const revision = await getByUuid(ctx, "widget_drawing_revisions", activeRevisionId);
  if (
    !revision ||
    revision.canvas_id !== canvasId ||
    revision.deleted_at !== undefined ||
    revision.moderation_status !== "visible"
  ) {
    fail("23514", "active widget revision must be a visible revision for the same canvas");
  }
}

/** The couple's canvas, created on first use. The caller checks couple access. */
export async function getOrCreateWidgetCanvas(ctx: WriterCtx, coupleId: string): Promise<Doc<"widget_canvases">> {
  const canvas = await ctx.db
    .query("widget_canvases")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .unique();
  if (canvas) return canvas;
  await assertWidgetCanvasCoupleAllowed(ctx, coupleId);
  const now = nowIso();
  const docId = await ctx.db.insert("widget_canvases", {
    id: newUuid(),
    couple_id: coupleId,
    created_at: now,
    updated_at: now,
  });
  return (await ctx.db.get(docId))!;
}

/**
 * Port of the `handle_widget_drawing_revision_created` trigger: streak activity,
 * the silent WidgetKit refresh, the silent app refresh, and, with `alert`, the visible alert.
 */
async function handleWidgetDrawingRevisionCreated(
  ctx: WriterCtx,
  revision: Doc<"widget_drawing_revisions">,
  alert: boolean,
  pendingGrant: boolean,
): Promise<void> {
  const canvas = await getByUuid(ctx, "widget_canvases", revision.canvas_id);
  if (!canvas) return;
  await applyCoupleActivity(ctx, {
    couple_id: canvas.couple_id,
    user_id: revision.author_user_id,
    couple_day_id: await getOrCreateCoupleDayAt(ctx, canvas.couple_id, revision.created_at),
    activity_kind: "widget_drawing_saved",
    occurred_at: revision.created_at,
    dedupe_key: `widget_drawing_saved:${revision.id}`,
    metadata: { canvas_id: revision.canvas_id },
  });
  if (!pendingGrant) await notifyWidgetDrawing(ctx, canvas, revision, alert);
}

/** Refresh a recipient only once the corresponding file and geometry are readable. */
export async function notifyWidgetDrawing(
  ctx: WriterCtx, canvas: Doc<"widget_canvases">, revision: Doc<"widget_drawing_revisions">, alert: boolean,
): Promise<void> {
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", canvas.couple_id).eq("status", "active"))
    .collect();
  const recipient = members.find((member) => member.user_id !== revision.author_user_id);
  const payload = {
    type: "widget_updated",
    couple_id: canvas.couple_id,
    canvas_id: revision.canvas_id,
    revision_id: revision.id,
    actor_user_id: revision.author_user_id,
    route: "widget",
    deeplink: "paeonia://widget/drawing",
  };
  if (recipient) {
    try {
      await enqueueWidgetPushForUser(ctx, {
        recipient_user_id: recipient.user_id,
        kind: "widget_updated",
        payload,
        dedupe_key: `widgetkit:${revision.id}`,
        apns_collapse_id: `widget:${canvas.couple_id}`,
        scheduled_for: null,
      });
    } catch {
      // WidgetKit push delivery must never make saving a drawing fail.
    }
  }

  // Silent refresh: wakes the partner's app to pull the new drawing.
  await enqueuePartnerNotification(ctx, {
    couple_id: canvas.couple_id,
    actor_user_id: revision.author_user_id,
    kind: "widget_updated",
    payload,
    dedupe_key: `widget_updated:${revision.id}`,
    redaction_level: "private",
    apns_push_type: "background",
    apns_collapse_id: `widget:${canvas.couple_id}`,
    scheduled_for: nowIso(),
  });
  if (!alert) return;
  // Alert: lock-screen banner, gated on the partner's alert toggle.
  await enqueueWidgetUpdateAlert(ctx, {
    couple_id: canvas.couple_id,
    author_user_id: revision.author_user_id,
    canvas_id: revision.canvas_id,
    revision_id: revision.id,
  });
}

/**
 * Inserts a revision whose author and payload asset the caller has checked, runs its side
 * effects, and makes it the canvas's active revision. `alert: false` sends the partner
 * the silent refreshes only. Returns the revision and the canvas's new `updated_at`.
 */
export async function insertWidgetDrawingRevision(
  ctx: WriterCtx,
  canvas: Doc<"widget_canvases">,
  input: {
    id: string;
    authorUserId: string;
    parentRevisionId: string | undefined;
    payloadMediaAssetId: string;
    payload: WidgetDrawingPayload;
    alert: boolean;
    pendingGrant?: boolean;
  },
): Promise<{ revision: Doc<"widget_drawing_revisions">; updatedAt: string }> {
  const { payload } = input;
  const now = nowIso();
  const docId = await ctx.db.insert("widget_drawing_revisions", {
    id: input.id,
    canvas_id: canvas.id,
    author_user_id: input.authorUserId,
    parent_revision_id: input.parentRevisionId,
    payload_media_asset_id: input.payloadMediaAssetId,
    payload_bytes: payload.payloadBytes,
    format: "pkdrawing",
    format_version: 1,
    uncompressed_bytes: payload.uncompressedBytes,
    compression: payload.compression,
    stroke_count: payload.strokeCount,
    point_count: payload.pointCount,
    bounds: payload.bounds,
    renderer_version: 1,
    client_decode_validated_at: payload.validatedAt,
    client_renderer_version: payload.rendererVersion,
    client_validation_version: payload.validationVersion,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  const revision = (await ctx.db.get(docId))!;
  await handleWidgetDrawingRevisionCreated(ctx, revision, input.alert, input.pendingGrant ?? false);

  await assertWidgetCanvasActiveRevisionAllowed(ctx, canvas.id, revision.id);
  const updatedAt = nowIso();
  await ctx.db.patch(canvas._id, { active_revision_id: revision.id, updated_at: updatedAt });
  return { revision, updatedAt };
}

/** A revision whose drawing a person may see: not removed, not moderated, with a usable stored file. */
export function payloadIsVisible(
  revision: Doc<"widget_drawing_revisions"> | null,
  asset: Doc<"media_assets"> | null,
  viewer?: string,
): boolean {
  return (
    revision !== null &&
    revision.deleted_at === undefined &&
    revision.moderation_status === "visible" &&
    asset !== null &&
    (!asset.encrypted_descriptor || !asset.storage_path.startsWith("drafts/") ||
      !!asset.shared_encrypted_descriptor || viewer === asset.owner_user_id) &&
    isUsableMediaAsset(asset)
  );
}

