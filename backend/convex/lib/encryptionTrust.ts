import type { Infer } from "convex/values";
import { v } from "convex/values";
import type { Doc } from "../_generated/dataModel";
import { internal } from "../_generated/api";
import { findCurrentCouple, hasRelationshipBlock, listActiveMembers } from "./access";
import { assertNoPendingAccountDeletion } from "./accountDeletion";
import { sha256Hex } from "./crypto";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./db";
import { currentEncryptionEpoch, decoded, encryptionAccount, refuseEncryption, verifySignature } from "./encryption";
import { certificate, installation, publicAccount } from "./encryptionTables";
import { newUuid, uuidArg } from "./ids";
import { retireLegacyDerivatives } from "./legacyRetirement";
import { retirePrivateInvite } from "./privateInvites";
import { nowIso } from "./time";
import { endLiveCallOfCouple } from "./calls";
import { revokeLiveRooms } from "../liveRelay";

export const vault = v.object({ ...publicAccount.fields, backup: v.string(), signature: v.string() });
export const epochFields = v.object({
  id: v.string(), couple_id: v.string(), creator_id: v.string(), creator_archive_id: v.string(),
  partner_archive_id: v.string(), sender_device_id: v.string(), generation: v.number(),
  predecessor: v.string(), envelope: v.string(), signature: v.string(),
});

type Account = Infer<typeof publicAccount>;
type Device = Infer<typeof installation>;
type Certificate = Infer<typeof certificate>;
type Epoch = Infer<typeof epochFields>;

/** All transcript fields use canonical ASCII: UUID, integer, base64, hex or a fixed literal. */
export function accountMessage(account: Account): string {
  return ["account1", account.user_id, account.archive_id, account.generation, account.predecessor,
    account.signing_key, account.agreement_key].join(".");
}

export function deviceMessage(device: Device): string {
  return ["device1", device.user_id, device.archive_id, device.id, device.signing_key, device.agreement_key].join(".");
}

export function epochMessage(epoch: Epoch): string {
  return ["epoch1", epoch.couple_id, epoch.id, epoch.generation, epoch.predecessor, epoch.creator_id,
    epoch.creator_archive_id, epoch.partner_archive_id, epoch.sender_device_id, epoch.envelope].join(".");
}

export function challengeMessage(request: Doc<"encryption_requests">): string {
  return ["request1", request.id, request.user_id, request.archive_id, request.scope, request.approver_id,
    request.approver_archive_id, request.couple_id ?? "-", request.epoch_id ?? "-", request.challenge,
    Date.parse(request.expires_at), deviceMessage(request.device), request.commitment].join(".");
}

export async function checkPublicKeys(identity: Device | Account, userId: string) {
  if (identity.user_id !== userId || identity.archive_id !== uuidArg(identity.archive_id) ||
    identity.signing_key === identity.agreement_key || decoded(identity.agreement_key, 65)[0] !== 4 ||
    decoded(identity.signing_key, 65)[0] !== 4 || ("id" in identity && identity.id !== uuidArg(identity.id))) {
    return refuseEncryption();
  }
  // The signing key is checked by verifySignature. Validate the other point
  // before persisting a record which could never receive an HPKE envelope.
  try {
    await crypto.subtle.importKey("raw", decoded(identity.agreement_key, 65),
      { name: "ECDH", namedCurve: "P-256" }, false, []);
  } catch {
    return refuseEncryption();
  }
}

export function checkPacket(packet: string, maximum: number) {
  if (packet.length > maximum * 2 || !/^[A-Za-z0-9+/]+=*$/.test(packet)) return refuseEncryption();
  const bytes = decoded(packet);
  if (bytes.length < 28 || bytes.length > maximum) return refuseEncryption();
}

export async function checkedPair(ctx: ReaderCtx, userId: string) {
  const couple = await findCurrentCouple(ctx, userId);
  if (!couple || await hasRelationshipBlock(ctx, couple.pair_id)) return refuseEncryption();
  const members = await listActiveMembers(ctx, couple.id);
  const partner = members.find((member) => member.user_id !== userId);
  if (!partner || members.length !== 2) return refuseEncryption();
  await assertNoPendingAccountDeletion(ctx, userId);
  await assertNoPendingAccountDeletion(ctx, partner.user_id);
  const [own, other, epoch] = await Promise.all([
    encryptionAccount(ctx, userId), encryptionAccount(ctx, partner.user_id), currentEncryptionEpoch(ctx, couple.id),
  ]);
  if (!own || !other) return refuseEncryption();
  return { own, other, couple, epoch };
}

export async function verifyNewDevice(ctx: ReaderCtx, device: Certificate, account: Account) {
  await checkPublicKeys(device, account.user_id);
  if (device.archive_id !== account.archive_id || device.signing_key === account.signing_key ||
    device.agreement_key === account.agreement_key || await getByUuid(ctx, "encryption_devices", device.id)) {
    return refuseEncryption();
  }
  await verifySignature(account.signing_key, deviceMessage(device), device.certificate);
}

const deviceLimit = 32;

export async function addDevice(ctx: WriterCtx, device: Certificate, retiredAt?: string) {
  // A recovery key may certify one missing rotation signer. It is recorded
  // already retired in the same transaction as the replacement account.
  const limit = retiredAt ? deviceLimit + 1 : deviceLimit;
  const existing = await ctx.db.query("encryption_devices")
    .withIndex("by_archive_id", (q) => q.eq("archive_id", device.archive_id)).take(limit);
  if (existing.length >= limit || existing.some((row) => row.signing_key === device.signing_key ||
    row.agreement_key === device.agreement_key)) return refuseEncryption();
  await ctx.db.insert("encryption_devices", { ...device, created_at: nowIso(), revoked_at: retiredAt });
}

/** CAS on the active archive. One of two installations creating the first account wins. */
export async function installVault(
  ctx: WriterCtx, userId: string, account: Infer<typeof vault>, device: Certificate,
  previous: Doc<"encryption_accounts"> | null,
  installation: NonNullable<Doc<"encryption_accounts">["installation"]>, historyId?: string,
) {
  await checkPublicKeys(account, userId);
  const expected = previous ? await sha256Hex(accountMessage(previous)) : "-";
  const collision = await ctx.db.query("encryption_accounts")
    .withIndex("by_archive_id", (q) => q.eq("archive_id", account.archive_id)).unique();
  if (collision || account.generation !== (previous?.generation ?? 0) + 1 || account.predecessor !== expected ||
      (previous && (account.signing_key === previous.signing_key || account.agreement_key === previous.agreement_key))) {
    return refuseEncryption();
  }
  checkPacket(account.backup, 131_072);
  await verifySignature(account.signing_key, [accountMessage(account), account.backup].join("."), account.signature);
  await verifyNewDevice(ctx, device, account);
  const now = nowIso();
  if (previous) {
    if (installation.kind !== "rotate") {
      for (const id of [previous.history_id, previous.history_update?.grant_id]) {
        if (id) await ctx.scheduler.runAfter(0, internal.encryptionHistory.prune_grant, { id });
      }
    }
    // History uses public keys and certificates. Keeping every cumulative
    // encrypted backup here would make a directory read grow quadratically.
    // Earlier-key recovery uses the owner's locally retained signed receipt.
    await ctx.db.patch(previous._id, {
      superseded_at: now, history_id: undefined, history_update: undefined,
      backup: undefined, signature: undefined, import_progress: undefined,
    });
    const devices = await ctx.db.query("encryption_devices")
      .withIndex("by_archive_id", (q) => q.eq("archive_id", previous.archive_id)).collect();
    for (const old of devices) await ctx.db.patch(old._id, { revoked_at: now });
    const pending = await ctx.db.query("encryption_requests")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId)).order("desc").take(8);
    for (const request of pending) {
      if (!request.consumed_at && request.archive_id === previous.archive_id) await ctx.db.delete(request._id);
    }
  }
  const couple = await findCurrentCouple(ctx, userId);
  if (couple) {
    if (previous) await retireEpoch(ctx, couple.id, now);
    await endLiveCallOfCouple(ctx, couple.id);
    await revokeLiveRooms(ctx, couple.id);
  }
  const needsImport = previous
    ? previous.import_phase === "active" || previous.import_phase === "offered"
    : !!couple || await hasLegacyPersonalData(ctx, userId);
  await ctx.db.insert("encryption_accounts", {
    ...account, installation, history_id: historyId, created_at: now,
    history_update: installation.kind === "rotate" ? previous?.history_update : undefined,
    import_phase: needsImport ? "offered" : undefined, import_revision: previous?.import_revision,
  });
  await addDevice(ctx, device);
  if (!previous) await retireLegacyDerivatives(ctx, userId, couple?.id ?? null);
}

async function hasLegacyPersonalData(ctx: ReaderCtx, userId: string) {
  const [profile, draft] = await Promise.all([
    ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", userId)).unique(),
    ctx.db.query("first_day_drafts").withIndex("by_user_id", q => q.eq("user_id", userId)).unique(),
  ]);
  return !!(profile?.display_name || profile?.profile_photo_asset_id || profile?.provider_profile_photo_asset_id ||
    draft?.drawing || draft?.answer);
}

export async function retireEpoch(ctx: WriterCtx, coupleId: string, at: string) {
  await retirePrivateInvite(ctx, coupleId);
  // Even before the first proposal, a phone may have chosen how to compare keys.
  const choices = await ctx.db.query("partner_check_choices")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).collect();
  for (const row of choices) await ctx.db.delete(row._id);
  const epoch = await currentEncryptionEpoch(ctx, coupleId);
  if (epoch) await ctx.db.patch(epoch._id, { ended_at: at });
  const pending = await ctx.db.query("encryption_requests")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).take(64);
  for (const row of pending) await ctx.db.delete(row._id);
}

export async function checkedRequest(ctx: ReaderCtx, id: string) {
  const request = await getByUuid(ctx, "encryption_requests", uuidArg(id));
  if (!request || request.consumed_at || request.expires_at <= nowIso()) return refuseEncryption();
  await assertNoPendingAccountDeletion(ctx, request.user_id);
  const account = await encryptionAccount(ctx, request.user_id);
  if (account?.archive_id !== request.archive_id) return refuseEncryption();
  if (request.scope !== "personal") {
    const { other, couple, epoch } = await checkedPair(ctx, request.user_id);
    if (!epoch?.accepted_by || epoch.id !== request.epoch_id || couple.id !== request.couple_id ||
      other.user_id !== request.approver_id || other.archive_id !== request.approver_archive_id) return refuseEncryption();
  }
  return { request, account };
}

export async function newRequest(
  ctx: WriterCtx, userId: string, device: Device, scope: Doc<"encryption_requests">["scope"], commitment: string,
) {
  const account = await encryptionAccount(ctx, userId);
  if (!account || (scope !== "released") !== (account.archive_id === device.archive_id)) return refuseEncryption();
  const now = nowIso();
  const recent = await ctx.db.query("encryption_requests").withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .order("desc").take(8);
  if (recent.length >= 8 && recent.every((entry) => entry.expires_at > now)) return refuseEncryption();
  const pair = scope === "personal" ? null : await checkedPair(ctx, userId);
  if (pair && !pair.epoch?.accepted_by) return refuseEncryption();
  const approver = pair?.other ?? account;
  const row = {
    id: newUuid(), user_id: userId, archive_id: account.archive_id, device, scope, commitment, challenge: newUuid(),
    approver_id: approver.user_id, approver_archive_id: approver.archive_id,
    couple_id: pair?.couple.id, epoch_id: pair?.epoch?.id,
    created_at: now, expires_at: new Date(Date.now() + 600_000).toISOString(),
  };
  await ctx.db.insert("encryption_requests", row);
  return row;
}
