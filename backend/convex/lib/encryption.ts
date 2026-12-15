import type { Doc } from "../_generated/dataModel";
import { findCurrentCouple, listActiveMembers } from "./access";
import { getByUuid, type ReaderCtx } from "./db";
import { fail } from "./errors";

export function encryptionAccount(ctx: ReaderCtx, userId: string) {
  return ctx.db.query("encryption_accounts")
    .withIndex("by_user_current", (q) => q.eq("user_id", userId).eq("superseded_at", undefined)).unique();
}

export function currentEncryptionEpoch(ctx: ReaderCtx, coupleId: string) {
  return ctx.db.query("encryption_epochs")
    .withIndex("by_couple_current", (q) => q.eq("couple_id", coupleId).eq("ended_at", undefined)).unique();
}

/** Reopening a relationship may reuse all the same identifiers. A signed
 * preview or delivery receipt from before a separation must stay retired. */
export async function requireUnbrokenPair(ctx: ReaderCtx, prior: Doc<"encryption_epochs">) {
  const changed = await ctx.db.query("relationship_sync_events")
    .withIndex("by_couple_id_created_at_id", q => q.eq("couple_id", prior.couple_id).gte("created_at", prior.created_at))
    .filter(q => q.and(q.gt(q.field("_creationTime"), prior._creationTime), q.or(
      q.eq(q.field("event_kind"), "relationship_started"), q.eq(q.field("event_kind"), "relationship_ended"),
      q.eq(q.field("event_kind"), "relationship_deleted"),
    ))).first();
  if (changed) return refuseEncryption();
}

/** Only an isolated legacy deployment can accept old clients, and only before either person enrolls. */
export async function encryptionRequired(ctx: ReaderCtx, userId: string): Promise<boolean> {
  if (process.env.PAEONIA_LEGACY_UNENROLLED !== "1" || await encryptionAccount(ctx, userId)) return true;
  const couple = await findCurrentCouple(ctx, userId);
  if (!couple) return false;
  const members = await listActiveMembers(ctx, couple.id);
  const partner = members.find((member) => member.user_id !== userId);
  return !!partner && !!(await encryptionAccount(ctx, partner.user_id));
}

export function refuseEncryption(): never {
  return fail("42501", "verified encryption required");
}

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const token = /^[a-z0-9_:-]{1,160}$/;
const encoder = new TextEncoder();

/** Refuse alternate encodings so a byte-identical request has one wire representation. */
export function decoded(value: string, length?: number): Uint8Array<ArrayBuffer> {
  try {
    if (length !== undefined && value.length !== Math.ceil(length / 3) * 4) return refuseEncryption();
    const binary = atob(value);
    if ((length !== undefined && binary.length !== length) || btoa(binary) !== value) return refuseEncryption();
    return Uint8Array.from(binary, (character) => character.charCodeAt(0));
  } catch {
    return refuseEncryption();
  }
}

export async function verifySignature(key: string, value: string, signature: string) {
  const bytes = decoded(key, 65);
  if (bytes[0] !== 4) return refuseEncryption();
  try {
    const publicKey = await crypto.subtle.importKey("raw", bytes, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
    const valid = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" }, publicKey, decoded(signature, 64), encoder.encode(value),
    );
    if (!valid) return refuseEncryption();
  } catch {
    return refuseEncryption();
  }
}

export type SealedExpectation = {
  userId: string;
  coupleId: string | null;
  kind: string;
  object: string;
  revision: string;
  audience: "s" | "p" | "g";
  maxBytes: number;
  imported?: boolean;
};

export function sealedHeader(value: string) {
  if (typeof value !== "string" || !value.startsWith("p1.") || value.length > 16_777_216) return refuseEncryption();
  const parts = value.split(".", 15);
  const [, scope, author, couple, epoch, device, archive, kind, object, revision, ownerWrap, sharedWrap, body, signature] = parts;
  if (parts.length !== 14 || ![author, device, archive].every((id) => uuid.test(id)) ||
    ![kind, object, revision].every((part) => token.test(part))) return refuseEncryption();
  const imported = scope.startsWith("i");
  const audience = imported ? scope.slice(1) : scope;
  if (audience === "p") {
    if (couple !== "-" || epoch !== "-" || sharedWrap !== "-") return refuseEncryption();
  } else if (audience === "s" || audience === "g") {
    if (!uuid.test(couple) || !uuid.test(epoch)) return refuseEncryption();
    decoded(sharedWrap, 60);
  } else return refuseEncryption();
  decoded(ownerWrap, 60);
  decoded(signature, 64);
  const size = decoded(body).length - 28;
  if (size < 0) return refuseEncryption();
  return {
    author, device, epoch: epoch === "-" ? null : epoch, couple: couple === "-" ? null : couple,
    archive, kind, object, revision, audience, size, signature, imported,
  };
}

export function currentOwnerBackup(account: Doc<"encryption_accounts">) {
  const { backup, signature } = account;
  if (account.superseded_at || !backup || !signature) return refuseEncryption();
  return { backup, signature };
}

export function requireCurrentSigner(
  account: Doc<"encryption_accounts">, device: Doc<"encryption_devices"> | null,
) {
  if (!device || device.revoked_at || account.superseded_at || device.user_id !== account.user_id ||
      device.archive_id !== account.archive_id) return refuseEncryption();
  return device;
}

export async function activeEncryptionDevice(ctx: ReaderCtx, userId: string, deviceId: string, archiveId: string) {
  const [device, account] = await Promise.all([
    getByUuid(ctx, "encryption_devices", deviceId), encryptionAccount(ctx, userId),
  ]);
  if (account?.archive_id !== archiveId) return refuseEncryption();
  return requireCurrentSigner(account, device);
}

/** Authenticate before deduplication. Replays must still be authorized in the current membership period. */
export async function requireSealed(ctx: ReaderCtx, value: string, expected: SealedExpectation) {
  if (typeof value !== "string" || value.length > 1_024 + 4 * Math.ceil((expected.maxBytes + 28) / 3)) {
    return refuseEncryption();
  }
  const header = sealedHeader(value);
  if (header.imported !== (expected.imported ?? false) || header.author !== expected.userId || header.couple !== expected.coupleId ||
    header.kind !== expected.kind || header.audience !== expected.audience ||
    header.object !== expected.object.toLowerCase() || header.revision !== expected.revision.toLowerCase() ||
    header.size > expected.maxBytes) return refuseEncryption();
  const device = await activeEncryptionDevice(ctx, header.author, header.device, header.archive);
  if (header.couple) {
    const [epoch, members] = await Promise.all([
      currentEncryptionEpoch(ctx, header.couple), listActiveMembers(ctx, header.couple),
    ]);
    if (!epoch || epoch.id !== header.epoch || !epoch.accepted_by || members.length !== 2 ||
      !members.some((member) => member.user_id === header.author) ||
      (epoch.creator_id === header.author ? epoch.creator_archive_id : epoch.partner_archive_id) !== header.archive) {
      return refuseEncryption();
    }
  }
  await verifySignature(device.signing_key, value.slice(0, value.lastIndexOf(".")), header.signature);
  return header;
}
