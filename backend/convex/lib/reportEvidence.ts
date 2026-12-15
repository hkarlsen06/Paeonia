import { v, type Infer } from "convex/values";
import type { Doc, Id } from "../_generated/dataModel";
import { hmacSha256Hex, timingSafeEqual } from "./crypto";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { fail } from "./errors";
import { newUuid, optionalUuidArg, uuidArg } from "./ids";
import { isUsableMediaAsset } from "./mediaAssetState";
import { mediaByteLimit, mediaMimeMatchesType, storageSha256Hex } from "./mediaAssets";
import { blobIsReferenced } from "./mediaOrphans";
import { consumeRateLimit } from "./rateLimits";
import { snapshotMediaIds, type ResolvedReportTarget } from "./reportTargets";
import { nowIso } from "./time";

/*
 * Evidence a reporter chose to show the safety team. Their phone decrypted it, showed it to them, and
 * sent this readable copy with the report. Each attachment stays sealed under a fresh, single-use key
 * until that opening is submitted. The server cannot check it against the sealed original,
 * so the snapshot keeps it apart from what the server recorded and names its source.
 */

/** The consent text the app showed. A new wording gets a new number. */
export const REPORT_DISCLOSURE_VERSION = 1;

const MAX_ITEMS = 16;
const MAX_TEXT_CODE_POINTS = 4000;
const MAX_TOTAL_TEXT_CODE_POINTS = 20_000;
/** A disclosed file is uploaded just before the report. Older loose blobs belong to someone else's upload. */
const MAX_UPLOAD_AGE_MS = 3 * 3_600_000;
// The same ceiling as the server's own copies (`enqueueReportSnapshotAssets`).
const MAX_FILE_BYTES_PER_REPORT = 256 * 1024 * 1024;

/** Readable fields a reporter can disclose, per target kind. Anything else is refused. */
const TEXT_FIELDS: Record<string, readonly string[]> = {
  thread_message: ["body"],
  daily_answer: ["text", "option"],
  // A letter's card is a design the app offers, not words anyone wrote.
  letter: ["body"],
  memory: ["title"],
  memory_note: ["body"],
  profile: ["display_name"],
};

export const reportEvidenceArg = v.optional(
  v.union(
    v.null(),
    v.array(
      v.union(
        v.object({
          kind: v.literal("text"),
          field: v.string(),
          text: v.string(),
          revision: v.optional(v.union(v.null(), v.string())),
        }),
        v.object({
          kind: v.literal("file"),
          source_media_asset_id: v.string(),
          storage_id: v.string(),
          mime_type: v.string(),
          byte_size: v.number(),
          sha256: v.string(),
          ciphertext_sha256: v.string(),
          opening: v.string(),
          revision: v.optional(v.union(v.null(), v.string())),
        }),
      ),
    ),
  ),
);

type RawEvidence = NonNullable<Infer<typeof reportEvidenceArg>>;

type TextEvidence = { field: string; text: string; revision: string | null };
type FileEvidence = {
  source_media_asset_id: string;
  storage_id: string;
  mime_type: string;
  byte_size: number;
  sha256: string;
  ciphertext_sha256: string;
  opening: string;
  revision: string | null;
};

export type ReportEvidence = { texts: TextEvidence[]; files: FileEvidence[] };

const codePoints = (text: string) => Array.from(text).length;
// A value in the sealed wire format is never something the reporter read.
const looksSealed = (text: string) => /^p1\.i?[spg]\./.test(text.trimStart());

/**
 * Shapes, limits and duplicates, before anything is read. The order is the reporter's and is kept.
 * Fails with 23514 for anything the app never sends.
 */
export function parseReportEvidence(
  raw: RawEvidence | null | undefined,
  targetKind: string,
  disclosureVersion: number | null | undefined,
): ReportEvidence {
  const items = raw ?? [];
  if (items.length === 0) return { texts: [], files: [] };
  if (disclosureVersion !== REPORT_DISCLOSURE_VERSION) fail("23514", "report evidence needs the reporter's consent");
  if (items.length > MAX_ITEMS) fail("23514", "report evidence has too many items");
  const allowed = TEXT_FIELDS[targetKind] ?? [];
  const texts: TextEvidence[] = [];
  const files: FileEvidence[] = [];
  let totalText = 0;
  for (const item of items) {
    if (item.kind === "text") {
      if (!allowed.includes(item.field)) fail("23514", "report evidence field is not supported");
      if (texts.some((text) => text.field === item.field)) fail("23514", "report evidence repeats a field");
      const length = codePoints(item.text);
      if (item.text.trim() === "" || length > MAX_TEXT_CODE_POINTS || looksSealed(item.text)) {
        fail("23514", "report evidence text is not readable");
      }
      totalText += length;
      texts.push({ field: item.field, text: item.text, revision: optionalUuidArg(item.revision) ?? null });
    } else {
      const source = uuidArg(item.source_media_asset_id);
      if (files.some((file) => file.source_media_asset_id === source ||
          file.storage_id === item.storage_id || file.opening === item.opening)) {
        fail("23514", "report evidence repeats a file");
      }
      if (![item.sha256, item.ciphertext_sha256].every((digest) => /^[0-9a-fA-F]{64}$/.test(digest))) {
        fail("22023", "sha256 must be a 64 character hex string");
      }
      // Canonical base64 for exactly 32 bytes, including the two zero padding bits.
      if (!/^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$/.test(item.opening)) {
        fail("23514", "invalid attachment opening");
      }
      if (!Number.isInteger(item.byte_size) || item.byte_size <= 0) fail("23514", "byte size is out of range");
      files.push({
        source_media_asset_id: source,
        storage_id: item.storage_id,
        mime_type: item.mime_type.trim().toLowerCase(),
        byte_size: item.byte_size,
        sha256: item.sha256.toLowerCase(),
        ciphertext_sha256: item.ciphertext_sha256.toLowerCase(),
        opening: item.opening,
        revision: optionalUuidArg(item.revision) ?? null,
      });
    }
  }
  if (totalText > MAX_TOTAL_TEXT_CODE_POINTS) fail("23514", "report evidence text is too long");
  return { texts, files };
}

/** The media of a target the reporter can disclose: usable files the reported person owns. */
export async function disclosableMedia(ctx: ReaderCtx, target: ResolvedReportTarget): Promise<Doc<"media_assets">[]> {
  const assets: Doc<"media_assets">[] = [];
  for (const id of snapshotMediaIds(target.snapshot)) {
    const asset = await getByUuid(ctx, "media_assets", id);
    if (
      asset &&
      isUsableMediaAsset(asset) &&
      asset.owner_user_id === target.reported_user_id &&
      asset.bucket !== "report-snapshots" &&
      asset.bucket !== "problem-reports"
    ) {
      assets.push(asset);
    }
  }
  return assets;
}

/** Refuses a source file the reporter cannot disclose from this target. */
export async function requireDisclosableMedia(
  ctx: ReaderCtx,
  target: ResolvedReportTarget,
  sourceMediaAssetId: string,
): Promise<Doc<"media_assets">> {
  const asset = (await disclosableMedia(ctx, target)).find((item) => item.id === sourceMediaAssetId);
  if (!asset) return fail("42501", "report evidence file is not part of the reported content");
  return asset;
}

export type StoredReportEvidence = {
  source: "reporter_provided";
  /** Paeonia never compared this copy with the sealed original. */
  independently_verified: false;
  disclosure_version: number;
  disclosed_at: string;
  client_operation_id: string;
  target_id: string;
  target_aux_id: string | null;
  texts: { field: string; text: string; target_revision: string | null }[];
  files: {
    snapshot_asset_id: string;
    source_media_asset_id: string;
    media_type: Doc<"media_assets">["media_type"];
    mime_type: string;
    byte_size: number;
    sha256: string;
    ciphertext_sha256: string;
    opening: string;
    target_revision: string | null;
  }[];
};

/**
 * Checks the evidence against the target the reporter may read and keeps the disclosed files with the
 * report. A file becomes a `report_snapshot_assets` row that already holds its copy, so the report's
 * retention, moderation and storage deletion treat it like any other snapshot file. Returns null when
 * the reporter disclosed nothing.
 */
export async function storeReportEvidence(
  ctx: WriterCtx,
  input: {
    reporterUserId: string;
    reportId: string;
    operationId: string;
    targetId: string;
    targetAuxId: string | undefined;
    target: ResolvedReportTarget;
    evidence: ReportEvidence;
  },
): Promise<StoredReportEvidence | null> {
  const { reporterUserId, reportId, target, evidence, targetId, targetAuxId, operationId } = input;
  if (evidence.texts.length === 0 && evidence.files.length === 0) return null;
  const now = nowIso();

  for (const text of evidence.texts) {
    // The reporter must have read the version the server still holds. An edit since then makes the
    // app load the target again.
    if (text.revision !== target.evidence_revision) fail("40001", "report evidence is out of date");
  }

  const files: StoredReportEvidence["files"] = [];
  let bytes = 0;
  const media = evidence.files.length ? await disclosableMedia(ctx, target) : [];
  for (const file of evidence.files) {
    const source = media.find((item) => item.id === file.source_media_asset_id);
    if (!source) return fail("42501", "report evidence file is not part of the reported content");
    if (file.revision !== target.evidence_revision) fail("40001", "report evidence is out of date");
    const storageId = ctx.db.system.normalizeId("_storage", file.storage_id) as Id<"_storage"> | null;
    const blob = storageId ? await ctx.db.system.get(storageId) : null;
    if (!storageId || !blob) return fail("22023", "report evidence file was not uploaded");
    // Only a fresh upload nothing else holds can become evidence, so a known file id from a signed
    // link cannot pull someone's sealed file into a report and have its retention delete it.
    if (blob._creationTime < Date.now() - MAX_UPLOAD_AGE_MS || (await blobIsReferenced(ctx, storageId))) {
      fail("42501", "report evidence file is not available");
    }
    // CryptoKit AES-GCM combined form has a 12-byte nonce and a 16-byte tag.
    if (blob.size !== file.byte_size + 28 || file.byte_size > mediaByteLimit(source.media_type, source.upload_purpose)) {
      fail("23514", "byte size is out of range");
    }
    if (storageSha256Hex(blob.sha256) !== file.ciphertext_sha256) fail("23514", "uploaded file does not match its sha256 checksum");
    // Do not admit legacy drawing archives or audio formats the phone and reviewer cannot preview.
    if (!["image", "video", "voice"].includes(source.media_type) ||
        (source.media_type === "voice" && file.mime_type !== "audio/mp4") ||
        !mediaMimeMatchesType(source.media_type, file.mime_type, source.upload_purpose)) {
      fail("23514", "mime type does not match media type");
    }
    // The uploader commits to this disclosure before the blob receives an id. Neither the opening
    // nor a digest of the readable file accompanies an abandoned upload.
    const aad = ["report-file1", reporterUserId, target.target_kind, targetId, targetAuxId ?? "-", operationId,
      file.revision ?? "-", source.id, file.mime_type, String(file.byte_size), file.sha256].join(".");
    const binding = await hmacSha256Hex(file.opening, aad + "." + file.ciphertext_sha256);
    if (!timingSafeEqual(blob.contentType ?? "", "application/vnd.paeonia.report1." + binding)) {
      fail("42501", "report evidence file is not bound to this submission");
    }
    bytes += file.byte_size;
    if (bytes > MAX_FILE_BYTES_PER_REPORT) fail("23514", "report evidence files are too large");
    await consumeRateLimit(ctx, "mediaBytes", reporterUserId, file.byte_size);

    const id = newUuid();
    await ctx.db.insert("report_snapshot_assets", {
      id,
      provenance: "reporter_disclosed",
      report_id: reportId,
      source_media_asset_id: source.id,
      source_bucket: source.bucket as Doc<"report_snapshot_assets">["source_bucket"],
      source_storage_path: source.storage_path,
      bucket: "report-snapshots",
      storage_path: `${reportId}/${id}.bin`,
      media_type: source.media_type,
      byte_size: blob.size,
      sha256: file.ciphertext_sha256,
      copy_status: "copied",
      copy_completed_at: now,
      storage_delete_status: "none",
      storage_delete_attempts: 0,
      storage_id: storageId,
      created_at: now,
      updated_at: now,
    });
    files.push({
      snapshot_asset_id: id,
      source_media_asset_id: source.id,
      media_type: source.media_type,
      mime_type: file.mime_type,
      byte_size: file.byte_size,
      sha256: file.sha256,
      ciphertext_sha256: file.ciphertext_sha256,
      opening: file.opening,
      target_revision: file.revision,
    });
  }

  return {
    source: "reporter_provided",
    independently_verified: false,
    disclosure_version: REPORT_DISCLOSURE_VERSION,
    disclosed_at: now,
    client_operation_id: operationId,
    target_id: targetId,
    target_aux_id: targetAuxId ?? null,
    texts: evidence.texts.map((text) => ({ field: text.field, text: text.text, target_revision: text.revision })),
    files,
  };
}

/**
 * The receipt hash covers routing and consent only. A short disclosed answer would be guessable
 * from a deterministic hash. Compare the exact selection in the report's own retention domain,
 * including each upload id. A stale receipt cannot authorize a replay after the snapshot expires.
 */
export async function assertReportEvidence(
  ctx: ReaderCtx,
  reporter: string,
  reportId: string,
  operationId: string,
  submitted: ReportEvidence,
): Promise<void> {
  const mismatch = () => fail("23505", "client operation replay mismatch");
  const row = await ctx.db.query("report_snapshots")
    .withIndex("by_report_id", (q) => q.eq("report_id", reportId)).unique();
  const saved = row?.snapshot.reporter_evidence as StoredReportEvidence | undefined;
  if (!row || (row.delete_after && row.delete_after <= nowIso()) || row.snapshot.reporter_user_id !== reporter ||
      !saved || saved.client_operation_id !== operationId || saved.disclosure_version !== REPORT_DISCLOSURE_VERSION ||
      saved.texts.length !== submitted.texts.length || saved.files.length !== submitted.files.length) return mismatch();
  for (const [i, text] of submitted.texts.entries()) {
    const item = saved.texts[i];
    if (item.field !== text.field || item.text !== text.text || item.target_revision !== text.revision) return mismatch();
  }
  for (const [i, file] of submitted.files.entries()) {
    const item = saved.files[i];
    if (item.source_media_asset_id !== file.source_media_asset_id || item.target_revision !== file.revision ||
        item.mime_type !== file.mime_type || item.byte_size !== file.byte_size || item.sha256 !== file.sha256 ||
        item.ciphertext_sha256 !== file.ciphertext_sha256 || !timingSafeEqual(item.opening, file.opening)) return mismatch();
    const asset = await getByUuid(ctx, "report_snapshot_assets", item.snapshot_asset_id);
    if (asset?.report_id !== reportId || asset.storage_id !== file.storage_id ||
        asset.provenance !== "reporter_disclosed") return mismatch();
  }
}

/**
 * What the server recorded about a target without any of its content. An enrolled account's content
 * is sealed, and a server copy of it is unreadable and must not be kept as if it were evidence.
 * Every key is listed: a new snapshot field stays out until someone decides it is metadata.
 */
const METADATA_KEYS = new Set([
  "target_kind",
  "created_at",
  "moderation_status",
  "profile_moderation_status",
  "media_type",
  "upload_purpose",
  "media_asset_ids",
  "daily_answer_id",
  "memory_id",
  "memory_note_id",
  "memory_media_id",
  "media_asset_id",
  "motion_media_asset_id",
  "payload_media_asset_id",
  "profile_photo_asset_id",
  "message_id",
  "thread_id",
  "widget_drawing_revision_id",
  "canvas_id",
  "letter_id",
  "answer_user_id",
  "created_by_user_id",
  "last_edited_by_user_id",
  "note_user_id",
  "owner_user_id",
  "sender_user_id",
  "author_user_id",
  "reported_user_id",
  "body_revision",
  "answer_revision",
  "content_revision",
]);

export function contentFreeSnapshot(snapshot: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(snapshot).filter(([key]) => METADATA_KEYS.has(key)));
}

/** A sealed value the reporter's phone can open, or nothing. Legacy plaintext is never offered. */
const sealed = (value: string | undefined) => (value !== undefined && value.startsWith("p1.") ? value : undefined);

export type ReportEvidenceSource = {
  target_kind: string;
  reported_user_id: string;
  revision: string | null;
  texts: { field: string; value: string; object: string }[];
  files: { media_asset_id: string; media_type: string; upload_purpose: string }[];
};

/**
 * The sealed values of a target the reporter may read, for the preview their phone decrypts. The
 * phone builds each binding itself and checks the author, so this hands out nothing a normal read of
 * the same content would not.
 */
export async function reportEvidenceSource(
  ctx: ReaderCtx,
  target: ResolvedReportTarget,
  targetId: string,
): Promise<ReportEvidenceSource> {
  const texts: ReportEvidenceSource["texts"] = [];
  const push = (field: string, value: string | undefined, object = targetId) => {
    const wire = sealed(value);
    if (wire !== undefined) texts.push({ field, value: wire, object });
  };
  switch (target.target_kind) {
    case "thread_message": {
      const message = await getByUuid(ctx, "thread_messages", targetId);
      push("body", message?.sealed_body);
      break;
    }
    case "daily_answer": {
      const answer = await getByUuid(ctx, "daily_question_answers", targetId);
      if (answer) {
        const object = `${answer.id}:${answer.answer_topic_id ?? answer.instance_id}`;
        push("text", answer.sealed_text, object);
        push("option", answer.sealed_option_choice, object);
      }
      break;
    }
    case "letter": {
      const letter = await getByUuid(ctx, "letters", targetId);
      push("body", letter?.body);
      break;
    }
  }
  const files = (await disclosableMedia(ctx, target)).map((asset) => ({
    media_asset_id: asset.id,
    media_type: asset.media_type,
    upload_purpose: asset.upload_purpose,
  }));
  return {
    target_kind: target.target_kind,
    reported_user_id: target.reported_user_id,
    revision: target.evidence_revision,
    texts,
    files,
  };
}
