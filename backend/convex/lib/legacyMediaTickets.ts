import { internal } from "../_generated/api";
import type { Id } from "../_generated/dataModel";
import { hmacSha256Hex, timingSafeEqual } from "./crypto";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./db";
import { refuseEncryption, sealedHeader } from "./encryption";
import { newUuid, uuidArg } from "./ids";
import { requireImportScope } from "./legacyAuthorization";
import {
  commitAction, discardUnreferenced, type Replacement, stageAction, staged, swapMedia, type Ticket, validateReplacement,
} from "./legacyMediaProtection";
import { legacyMediaSource, type LegacyMediaSource } from "./legacyMediaSource";
import type { ImportScope } from "./legacySource";
import { isUsableMediaAsset } from "./mediaAssetState";
import { consumeRateLimit } from "./rateLimits";

// Well inside the ordinary orphan sweep's three-hour grace for a newly uploaded file.
const lifetime = 45 * 60 * 1000;

async function sourceFor(ctx: ReaderCtx, scope: ImportScope, id: string, version: string) {
  const source = await legacyMediaSource(ctx, scope, await getByUuid(ctx, "media_assets", id));
  if (!source || "unsupported" in source || source.version !== version) return refuseEncryption();
  return source;
}

async function requireTicket(ctx: ReaderCtx, id: string) {
  const ticket = await getByUuid(ctx, "legacy_media_uploads", uuidArg(id));
  if (!ticket || ticket.expires_at <= Date.now()) return refuseEncryption();
  return ticket;
}

function matches(ticket: Ticket, scope: ImportScope, proof: string) {
  const header = sealedHeader(proof);
  return ticket.owner_user_id === scope.userId && ticket.device_id === header.device &&
    (ticket.couple_id ?? null) === scope.coupleId && (ticket.partner_id ?? null) === scope.partnerId &&
    (ticket.epoch_id ?? null) === header.epoch;
}

async function currentSource(ctx: ReaderCtx, ticket: Ticket, proof: string, action: string) {
  const scope = await requireImportScope(ctx, proof, action);
  if (!matches(ticket, scope, proof)) return refuseEncryption();
  return sourceFor(ctx, scope, ticket.asset_id, ticket.source_version);
}

function manifest(source: LegacyMediaSource) {
  const { asset } = source;
  return {
    id: asset.id, owner_user_id: asset.owner_user_id, reserved_parent_id: asset.reserved_parent_id,
    reserved_parent_kind: asset.reserved_parent_kind,
    reserved_by_client_operation_id: asset.reserved_by_client_operation_id,
    upload_purpose: asset.upload_purpose, media_type: asset.media_type, personal: !asset.couple_id,
    share_profile: source.attachment.shareProfile ?? false,
    mime_type: asset.media_type === "drawing_payload" ? "application/octet-stream" : asset.mime_type,
    file_extension: source.extension, byte_size: asset.byte_size, sha256: asset.sha256,
    width: asset.width, height: asset.height, duration_ms: asset.duration_ms,
    accessibility_text: source.description, geometry: source.geometry,
  };
}

export async function discardLegacyMediaTicket(ctx: WriterCtx, ticket: Ticket) {
  await ctx.db.delete(ticket._id);
  if (ticket.storage_id) await discardUnreferenced(ctx, ticket.storage_id);
}

export async function expireMediaImport(ctx: WriterCtx, { ticket: id }: { ticket: string }) {
  const ticket = await getByUuid(ctx, "legacy_media_uploads", id);
  if (ticket && ticket.expires_at <= Date.now()) await discardLegacyMediaTicket(ctx, ticket);
  return null;
}

export async function beginMediaImport(ctx: WriterCtx, args: { proof: string; asset_id: string; version: string }) {
  const id = uuidArg(args.asset_id);
  if (!/^[a-f0-9]{64}$/.test(args.version)) return refuseEncryption();
  const scope = await requireImportScope(ctx, args.proof, `media-reserve:${id}:${args.version}`);
  const source = await sourceFor(ctx, scope, id, args.version);
  let ticket = await ctx.db.query("legacy_media_uploads").withIndex("by_asset_id", q => q.eq("asset_id", id)).unique();
  // A newly approved installation can take over only after begin moved import_progress to it.
  // It never inherits another installation's replacement or challenges.
  if (ticket && (ticket.expires_at <= Date.now() || ticket.source_version !== source.version ||
      !matches(ticket, scope, args.proof))) {
    await discardLegacyMediaTicket(ctx, ticket);
    ticket = null;
  }
  if (!ticket) {
    const { device, epoch } = sealedHeader(args.proof);
    const inserted = await ctx.db.insert("legacy_media_uploads", {
      id: newUuid(), owner_user_id: scope.userId, asset_id: id, device_id: device, epoch_id: epoch ?? undefined,
      couple_id: scope.coupleId ?? undefined, partner_id: scope.partnerId ?? undefined,
      source_version: source.version, expires_at: Date.now() + lifetime, source_challenge: newUuid(),
    });
    ticket = await ctx.db.get(inserted);
    if (!ticket) return refuseEncryption();
    await ctx.scheduler.runAfter(lifetime, internal.legacyMedia.expire, { ticket: ticket.id });
  }
  const existing = staged(ticket);
  let upload_url: string | undefined;
  if (!existing) {
    await consumeRateLimit(ctx, "mediaUpload", scope.userId);
    upload_url = await ctx.storage.generateUploadUrl();
  }
  // Storage ids and download challenges are not returned by reservation replay.
  return {
    ticket: ticket.id, version: source.version, source: manifest(source), upload_url,
    staged: existing && {
      byte_size: existing.byte_size, sha256: existing.sha256, encrypted_descriptor: existing.encrypted_descriptor,
      shared_encrypted_descriptor: existing.shared_encrypted_descriptor,
      accessibility_text: existing.accessibility_text, sealed_bounds: existing.sealed_bounds,
    },
  };
}

export async function stageMediaImport(ctx: WriterCtx, args: Replacement & { ticket: string; proof: string }) {
  const { ticket: id, proof, ...replacement } = args;
  const ticket = await requireTicket(ctx, id);
  const action = await stageAction(ticket, replacement);
  const source = await currentSource(ctx, ticket, proof, action);
  await validateReplacement(ctx, ticket, source, replacement);
  const existing = staged(ticket);
  if (existing) {
    if (await stageAction(ticket, existing) !== action) return refuseEncryption();
  } else {
    await consumeRateLimit(ctx, "mediaBytes", ticket.owner_user_id, replacement.byte_size);
    await ctx.db.patch(ticket._id, replacement);
  }
  return null;
}

// The owner learns this value only from the authorized check GET. Bind it to the
// original device and ticket so an exact retry still verifies after the swap removed the ticket.
async function readbackChallenge(ticket: string, asset: string, sha: string, proof: string) {
  const secret = process.env.PAEONIA_MEDIA_URL_SECRET;
  if (!secret) return refuseEncryption();
  const { author, device, epoch } = sealedHeader(proof);
  const mac = await hmacSha256Hex(secret, ["legacy-media-readback-v1", ticket, asset, sha, author, device, epoch].join("."));
  return uuidArg(mac.slice(0, 32));
}

export type LegacyDownload = { storage_id: Id<"_storage">; size: number; challenge: string };

export async function checkMediaImport(
  ctx: WriterCtx, args: { ticket: string; proof: string; phase: string },
): Promise<LegacyDownload> {
  const ticket = await requireTicket(ctx, args.ticket);
  if (args.phase !== "source" && args.phase !== "check") return refuseEncryption();
  const check = args.phase === "check";
  const digest = check ? ticket.sha256 : ticket.source_version;
  if (!digest) return refuseEncryption();
  const source = await currentSource(ctx, ticket, args.proof, `media-${args.phase}:${ticket.id}:${digest}`);
  await consumeRateLimit(ctx, "mediaLink", ticket.owner_user_id, Math.min(10, Math.ceil(source.asset.byte_size / 1024 ** 2)));
  if (!check) {
    return { storage_id: source.asset.storage_id, size: source.asset.byte_size, challenge: ticket.source_challenge };
  }
  const value = staged(ticket);
  if (!value) return refuseEncryption();
  await validateReplacement(ctx, ticket, source, value);
  const challenge = await readbackChallenge(ticket.id, ticket.asset_id, value.sha256, args.proof);
  return { storage_id: value.storage_id, size: value.byte_size, challenge };
}

export async function commitMediaImport(
  ctx: WriterCtx, args: { proof: string; ticket: string; asset_id: string; challenge: string; sha256: string },
) {
  const id = uuidArg(args.ticket);
  const assetId = uuidArg(args.asset_id);
  if (!/^[a-f0-9]{64}$/.test(args.sha256)) return refuseEncryption();
  const challenge = uuidArg(args.challenge);
  const action = await commitAction(id, assetId, challenge, args.sha256);
  const scope = await requireImportScope(ctx, args.proof, action);
  if (!timingSafeEqual(challenge, await readbackChallenge(id, assetId, args.sha256, args.proof))) return refuseEncryption();
  const ticket = await getByUuid(ctx, "legacy_media_uploads", id);
  if (!ticket) {
    // Idempotent acknowledgement of a committed swap whose response the phone lost.
    const asset = await getByUuid(ctx, "media_assets", assetId);
    if (asset?.owner_user_id !== scope.userId || !asset.encrypted_descriptor ||
        (asset.couple_id && asset.couple_id !== scope.coupleId) || !isUsableMediaAsset(asset) ||
        asset.sha256 !== args.sha256) return refuseEncryption();
    const header = sealedHeader(asset.encrypted_descriptor);
    if (!header.imported || header.device !== sealedHeader(args.proof).device) return refuseEncryption();
    return null;
  }
  const value = staged(ticket);
  if (ticket.expires_at <= Date.now() || ticket.asset_id !== assetId || !matches(ticket, scope, args.proof) ||
      !value || value.sha256 !== args.sha256) return refuseEncryption();
  const source = await sourceFor(ctx, scope, assetId, ticket.source_version);
  await validateReplacement(ctx, ticket, source, value);
  await swapMedia(ctx, ticket, source, value);
  return null;
}
