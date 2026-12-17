// Shared fixtures for the media, memories, threads, and widget tests. The two dots in the
// file name keep Convex from bundling it, and vitest does not run it.
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { addMs, nowIso } from "./lib/time";
import type { TestConvex, TestUser } from "./test.setup";

export function setMediaEnv() {
  process.env.PAEONIA_MEDIA_URL_SECRET = "test-media-secret";
  process.env.CONVEX_SITE_URL = "https://actions.example.test";
}

let sequence = 0;
const clientId = newUuid();

/** Fresh client-operation arguments. Pass `operationId` to replay an operation. */
export function op(operationId: string = newUuid()) {
  sequence += 1;
  return {
    p_client_operation_id: operationId,
    p_client_id: clientId,
    p_client_sequence: sequence,
    p_local_created_at: nowIso(),
  };
}

/** The error a failed Convex function threw: `{ code, message }`. */
export async function failure(promise: Promise<unknown>): Promise<{ code: string; message: string }> {
  try {
    await promise;
  } catch (error) {
    const data = (error as { data?: unknown }).data;
    if (data && typeof data === "object" && "code" in data) {
      return data as { code: string; message: string };
    }
    throw error;
  }
  throw new Error("expected the call to fail");
}

/** Stores bytes the way an upload URL does, including the content type Convex records. */
export async function storeBlob(t: TestConvex, bytes: Uint8Array, contentType: string): Promise<string> {
  return await t.run(async (ctx) => {
    const storageId = await ctx.storage.store(new Blob([bytes as BlobPart], { type: contentType }));
    // convex-test does not record the content type, the real backend does.
    await ctx.db.patch(storageId as never, { contentType } as never);
    return storageId;
  });
}

export type UploadSpec = {
  kind: "memory_media" | "thread_message_media" | "daily_answer_media" | "widget_drawing_revision" | "game_move" | "exquisite_corpse_part" | "story" | "guess_my_spot_round" | "profile_photo" | "letter" | "widget_photo" | "problem_report";
  purpose: "memory_photo" | "voice_note" | "thread_media" | "daily_answer_media" | "widget_drawing_payload" | "game_drawing_payload" | "exquisite_corpse_drawing" | "exquisite_corpse_strip" | "story_photo" | "guess_my_spot_photo" | "profile_photo" | "letter_image" | "widget_photo" | "problem_report_screenshot";
  mediaType: "image" | "video" | "voice" | "drawing_payload";
  extension: string;
  mime: string;
  parentId?: string;
  coupleId?: string;
  canvasId?: string;
  gameId?: string;
  pathContext?: Record<string, unknown>;
  bytes?: Uint8Array;
  accessibilityText?: string;
  /** A video's length. Videos default to 4 seconds. */
  durationMs?: number;
};

export type Uploaded = {
  assetId: string;
  parentId: string;
  storageId: string;
  bucket: string;
  storagePath: string;
  bytes: Uint8Array;
  sha256: string;
  reserveOperationId: string;
};

export const photo = (coupleId: string, kind: UploadSpec["kind"] = "memory_media", purpose: UploadSpec["purpose"] = "memory_photo"): UploadSpec => ({
  kind,
  purpose,
  mediaType: "image",
  extension: "jpg",
  mime: "image/jpeg",
  coupleId,
});

export const video = (coupleId: string, kind: UploadSpec["kind"] = "memory_media", purpose: UploadSpec["purpose"] = "memory_photo"): UploadSpec => ({
  kind,
  purpose,
  mediaType: "video",
  extension: "mp4",
  mime: "video/mp4",
  coupleId,
});

/**
 * An encrypted couple whose members seal like the app: `createCouple` plus keys, devices and an accepted epoch.
 * `first` and `second` are the pair's `alice` and `bob`. Upload with `uploadAsset`.
 */
export async function sealedCouple() {
  const pair = await encryptedPair();
  return { ...pair, first: pair.alice, second: pair.bob };
}

/** A signed-in member of `encryptedPair()`, which can seal like the app does. */
export type SealingUser = TestUser & {
  seal: (kind: string, object: string, revision: string, plaintext: string, audience?: "s" | "p" | "g") => Promise<string>;
};

const sealedAudience: Record<string, "s" | "g" | "couple"> = {
  profile_photo: "couple", widget_drawing_payload: "couple",
  memory_photo: "s", story_photo: "s", game_drawing_payload: "s", widget_photo: "s",
  daily_answer_media: "g", thread_media: "g", voice_note: "g", letter_image: "g",
  guess_my_spot_photo: "g", exquisite_corpse_drawing: "g", exquisite_corpse_strip: "g",
};

/** The audience the server expects an upload purpose's envelopes to name. */
export function mediaAudience(purpose: string, coupleId: unknown): "s" | "p" | "g" {
  return sealedAudience[purpose] === "couple" ? (coupleId ? "s" : "p") : sealedAudience[purpose] ?? "s";
}

/** The arguments of a sealed `create_pending_media_upload`: `overrides` change the plain fields, then it is sealed for them. */
export async function sealedReservation(
  user: SealingUser, coupleId: string | undefined, overrides: Record<string, unknown> = {},
) {
  const base = {
    ...op(),
    p_media_asset_id: newUuid(),
    p_reserved_parent_kind: "memory_media",
    p_reserved_parent_id: newUuid(),
    p_upload_purpose: "memory_photo",
    p_media_type: "image",
    p_file_extension: "bin",
    ...(coupleId ? { p_couple_id: coupleId } : {}),
    ...overrides,
  } as {
    p_client_operation_id: string; p_client_id: string; p_client_sequence: number; p_local_created_at: string;
    p_media_asset_id: string; p_reserved_parent_kind: string; p_reserved_parent_id: string;
    p_upload_purpose: string; p_media_type: string; p_file_extension: string; p_couple_id?: string;
  };
  const object = `${base.p_media_asset_id}:${base.p_reserved_parent_id}:${base.p_media_type}`;
  return {
    ...base,
    p_encrypted_reservation: await user.seal(
      `media_reserve_${base.p_upload_purpose}`, object, base.p_client_operation_id, "1",
      mediaAudience(base.p_upload_purpose, base.p_couple_id),
    ),
  };
}

/**
 * Reserves, uploads and finalizes one sealed asset, the way the app does. The file is opaque bytes
 * (`spec.bytes` must be longer than 56 when given), so `mime`, `extension` and the dimensions of the
 * spec play no part. Without `spec.coupleId` a profile photo or first day drawing is private to its owner.
 */
export async function uploadSealedAsset(t: TestConvex, user: SealingUser, spec: UploadSpec): Promise<Uploaded> {
  const parentId = spec.parentId ?? newUuid();
  const assetId = newUuid();
  const reserveOperationId = newUuid();
  const audience = mediaAudience(spec.purpose, spec.coupleId);
  const object = `${assetId}:${parentId}:${spec.mediaType}`;
  const pathContext = spec.pathContext ?? (spec.canvasId ? { canvas_id: spec.canvasId }
    : spec.gameId ? { game_id: spec.gameId } : undefined);
  const [reservation] = await user.as.mutation(api.media.create_pending_media_upload, {
    ...op(reserveOperationId),
    p_media_asset_id: assetId,
    p_reserved_parent_kind: spec.kind,
    p_reserved_parent_id: parentId,
    p_upload_purpose: spec.purpose,
    p_media_type: spec.mediaType,
    p_file_extension: "bin",
    p_encrypted_reservation: await user.seal(`media_reserve_${spec.purpose}`, object, reserveOperationId, "1", audience),
    ...(spec.coupleId ? { p_couple_id: spec.coupleId } : {}),
    ...(pathContext ? { p_path_context: pathContext } : {}),
    ...(spec.accessibilityText !== undefined ? {
      p_accessibility_text: await user.seal(
        "media_description", ["thread_message_media", "memory_media"].includes(spec.kind) ? assetId : parentId,
        reserveOperationId, spec.accessibilityText, spec.coupleId ? "g" : "p",
      ),
    } : {}),
  });
  const bytes = spec.bytes ?? crypto.getRandomValues(new Uint8Array(512));
  const mime = "application/octet-stream";
  const storageId = await storeBlob(t, bytes, mime);
  const sha256 = await sha256Hex(bytes);
  const revision = `${reserveOperationId}:${bytes.byteLength}:${sha256}`;
  await user.as.mutation(api.media.finalize_media_upload, {
    ...op(),
    p_media_asset_id: assetId,
    p_reserved_by_client_operation_id: reserveOperationId,
    p_bucket: reservation.bucket,
    p_storage_path: reservation.storage_path,
    p_storage_id: storageId,
    p_reserved_parent_kind: spec.kind,
    p_reserved_parent_id: parentId,
    p_upload_purpose: spec.purpose,
    p_media_type: spec.mediaType,
    p_mime_type: mime,
    p_byte_size: bytes.byteLength,
    p_sha256_hex: sha256,
    p_encrypted_descriptor: await user.seal(`media_${spec.purpose}`, object, revision, "private descriptor", audience),
  });
  return {
    assetId, parentId, storageId, bucket: reservation.bucket, storagePath: reservation.storage_path,
    bytes, sha256, reserveOperationId,
  };
}

/**
 * The payload description a sealed drawing carries into `submit_widget_drawing_revision` and the first day
 * draft: the file's size and checksum, and its sealed geometry. Without `coupleId` the drawing is private to its owner.
 */
export async function widgetPayloadArgs(user: SealingUser, up: Uploaded, coupleId?: string) {
  return {
    p_payload_media_asset_id: up.assetId,
    p_payload_bytes: up.bytes.length,
    p_sha256_hex: up.sha256,
    p_bounds: {
      sealed: await user.seal(coupleId ? "widget_bounds" : "widget_draft_bounds", up.assetId, up.assetId, "bounds", coupleId ? "s" : "p"),
    },
    p_client_decode_validated_at: nowIso(),
    p_client_renderer_version: "1",
    p_client_validation_version: "1",
  };
}

/**
 * One location sharing choice, signed the way the phone signs it: the approval names the exact choice the person
 * saw, so the call reads the stored version first. Turning sharing off needs no approval.
 */
export async function sealedSharingChoice(
  p: { t: TestConvex; coupleId: string },
  user: SealingUser,
  options: { enabled?: boolean; pause?: string | null; overrides?: Record<string, unknown> } = {},
) {
  const { enabled = true, pause = null, overrides = {} } = options;
  const write = op();
  const stored = await p.t.run((ctx) =>
    ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", p.coupleId).eq("user_id", user.userId))
      .unique(),
  );
  const at = addMs(nowIso(), 60_000);
  const args = {
    ...write,
    p_couple_id: p.coupleId,
    p_is_enabled: enabled,
    p_consent_version: enabled ? "location-sharing-v4" : null,
    p_source: "settings_toggle",
    p_paused_until: pause,
    p_local_created_at: at,
    p_expected_choice_at: stored?.choice_at ?? null,
    ...overrides,
  };
  if (!enabled) return user.as.mutation(api.location.update_location_sharing_preference, args);
  const facts = [
    write.p_client_operation_id, write.p_client_id, String(write.p_client_sequence), Date.parse(at),
    stored?.choice_at ? Date.parse(stored.choice_at) : "-", pause ? Date.parse(pause) : "-", "settings_toggle", "location-sharing-v4",
  ];
  const p_approval = await user.seal("location_consent", user.userId, await sha256Hex(facts.join("\n")), "");
  return user.as.mutation(api.location.update_location_sharing_preference, { ...args, p_approval });
}

/** A sealed position the way the phone sends it, padded to the size the server requires. */
export async function sealedFix(coupleId: string, owner: SealingUser, capturedAt = "2026-06-28T11:59:00.000Z", overrides: Record<string, unknown> = {}) {
  const write = op();
  const sealed = await owner.seal(
    "location_fix", owner.userId, `${write.p_client_operation_id}:${Date.parse(capturedAt)}`,
    JSON.stringify({ latitude: 59.911491, longitude: 10.757933, accuracy_m: 7.25 }).padEnd(192),
  );
  return { p_couple_id: coupleId, p_sealed_fix: sealed, p_captured_at: capturedAt, ...write, ...overrides };
}

/** The arguments of a sealed `create_memory` with a title and a note. `extra` adds or replaces fields, such as `p_media_asset_ids`. */
export async function sealedMemory(user: SealingUser, extra: Record<string, unknown> = {}, title = "Trip", date = "2026-10-01") {
  const memoryId = newUuid();
  const write = op();
  return {
    memoryId,
    args: {
      ...write,
      p_memory_id: memoryId,
      p_title: await user.seal("memory_title", memoryId, write.p_client_operation_id, title),
      p_note_body: await user.seal("memory_note", memoryId, write.p_client_operation_id, "Note"),
      p_memory_date: date,
      ...extra,
    },
  };
}

/**
 * The sealed body and its proof for a thread write on `route` (`couple:<id>`, `thread:<id>`, `memory:<id>`, ...).
 * The caller adds the thread's own arguments.
 */
export async function sealedThreadSend(user: SealingUser, route: string, text = "Hello") {
  const operation = op();
  const id = operation.p_client_operation_id;
  const body = await user.seal("thread_body", id, id, text);
  const links = await sha256Hex(["", "", "0"].join("|"));
  const digest = await sha256Hex([route, id, links, await sha256Hex(body)].join("|"));
  return { ...operation, p_body: body, p_message_auth: await user.seal("thread_send", digest, id, "1") };
}

/** Reserves, uploads, and finalizes one asset, like the app does. A member of `encryptedPair()` uploads it sealed. */
export async function uploadAsset(t: TestConvex, user: TestUser, spec: UploadSpec): Promise<Uploaded> {
  if ("seal" in user) return await uploadSealedAsset(t, user as SealingUser, spec);
  const parentId = spec.parentId ?? newUuid();
  const bytes = spec.bytes ?? new TextEncoder().encode(`bytes-${newUuid()}`);
  const reserveOperationId = newUuid();
  // A problem report screenshot is the one upload sent unsealed, and only with the person's disclosure.
  const disclosure = spec.purpose === "problem_report_screenshot" ? { p_support_disclosure: true } : {};
  const [reservation] = await user.as.mutation(api.media.create_pending_media_upload, {
    ...op(reserveOperationId),
    p_reserved_parent_kind: spec.kind,
    p_reserved_parent_id: parentId,
    p_upload_purpose: spec.purpose,
    p_media_type: spec.mediaType,
    p_file_extension: spec.extension,
    ...disclosure,
    ...(spec.accessibilityText !== undefined ? { p_accessibility_text: spec.accessibilityText } : {}),
    ...(spec.coupleId ? { p_couple_id: spec.coupleId } : {}),
    ...(spec.canvasId ? { p_path_context: { canvas_id: spec.canvasId } } : {}),
    ...(spec.gameId ? { p_path_context: { game_id: spec.gameId } } : {}),
    ...(spec.pathContext ? { p_path_context: spec.pathContext } : {}),
  });
  const storageId = await storeBlob(t, bytes, spec.mime);
  const sha256 = await sha256Hex(bytes);
  await user.as.mutation(api.media.finalize_media_upload, {
    ...op(),
    p_media_asset_id: reservation.media_asset_id,
    p_reserved_by_client_operation_id: reserveOperationId,
    p_bucket: reservation.bucket,
    p_storage_path: reservation.storage_path,
    p_storage_id: storageId,
    p_reserved_parent_kind: spec.kind,
    p_reserved_parent_id: parentId,
    p_upload_purpose: spec.purpose,
    p_media_type: spec.mediaType,
    p_mime_type: spec.mime,
    p_byte_size: bytes.length,
    p_sha256_hex: sha256,
    ...disclosure,
    ...(spec.mediaType === "image" ? { p_width: 100, p_height: 80 } : {}),
    ...(spec.mediaType === "voice" ? { p_duration_ms: 1500 } : {}),
    ...(spec.mediaType === "video" ? { p_width: 720, p_height: 1280, p_duration_ms: spec.durationMs ?? 4000 } : {}),
  });
  return {
    assetId: reservation.media_asset_id,
    parentId,
    storageId,
    bucket: reservation.bucket,
    storagePath: reservation.storage_path,
    bytes,
    sha256,
    reserveOperationId,
  };
}

/** Ends the couple the way leave_relationship does: the leaver is 'left', the partner gets a notice. */
export async function endCouple(t: TestConvex, coupleId: string, leaverUserId: string): Promise<void> {
  await t.run(async (ctx) => {
    const couple = await ctx.db
      .query("couples")
      .withIndex("by_pair_id_status")
      .filter((q) => q.eq(q.field("id"), coupleId))
      .unique();
    await ctx.db.patch(couple!._id, { status: "ended", ended_at: nowIso() });
    const members = await ctx.db
      .query("couple_members")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId))
      .collect();
    for (const member of members) {
      await ctx.db.patch(member._id, {
        status: member.user_id === leaverUserId ? "left" : "ended_notice_pending",
      });
    }
  });
}

/** A user who belongs to no couple. */
export { createSignedInUser } from "./test.setup";
