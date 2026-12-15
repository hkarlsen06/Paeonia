import { type Infer, v } from "convex/values";
import { sha256Hex } from "./crypto";
import { getByUuid, type WriterCtx } from "./db";
import {
  activeEncryptionDevice, encryptionAccount, refuseEncryption, requireCurrentSigner, verifySignature,
} from "./encryption";
import { certificate, vaultInstallation } from "./encryptionTables";
import {
  accountMessage, addDevice, type checkedPair, checkPacket, epochFields, epochMessage, installVault, vault,
  verifyNewDevice,
} from "./encryptionTrust";
import { uuidArg } from "./ids";
import { nowIso } from "./time";

export const archiveReceipt = v.object({
  account: vault, device: certificate, evidence: vaultInstallation, previous_device: v.optional(certificate),
});
export const restoredEpoch = v.object({
  ...epochFields.fields, sender_evidence: v.optional(certificate), acceptance_evidence: v.optional(certificate),
});
export const historicalEpoch = v.object({
  ...restoredEpoch.fields, accepted_by: v.optional(v.string()), acceptance: v.optional(v.string()),
});
type Pair = Awaited<ReturnType<typeof checkedPair>>;

async function receiptHash({ account, device, evidence, previous_device }: Infer<typeof archiveReceipt>) {
  return sha256Hex([
    await sha256Hex(accountMessage(account)), account.signature, device.certificate, evidence.kind, evidence.proof,
    evidence.previous_device_id ?? "-", evidence.previous_signature ?? "-", evidence.request_hash ?? "-",
    ...(previous_device ? [previous_device.certificate] : []),
  ].join("."));
}

/** Reinstalling a signed branch requires the private key of its final account.
 * A full device list uses the same one-step rotation proof. All writes share
 * one transaction, so a lost installation is never active between steps. */
export async function repairAccounts(
  ctx: WriterCtx, user: string, records: Infer<typeof archiveReceipt>[], proof: string,
) {
  const head = records.at(-1);
  if (!head || records.length > 32 || head.account.user_id !== user) return refuseEncryption();
  const hashes = await Promise.all(records.map(receiptHash));
  await verifySignature(head.account.signing_key, ["repair1", ...hashes].join("."), proof);
  for (const { account, device, evidence, previous_device } of records) {
    const previous = await encryptionAccount(ctx, user);
    const { kind, request_hash, previous_device_id: signer, previous_signature: approval } = evidence;
    if (device.id !== evidence.device_id || (previous_device && kind !== "rotate") || (kind === "create") !== (previous === null) ||
        (kind === "rotate") !== (signer !== undefined) || (signer === undefined) !== (approval === undefined) ||
        (kind === "released") !== (request_hash !== undefined)) return refuseEncryption();

    const signed = [account.signature, device.certificate];
    const statement = previous ? ["replace1", kind, previous.archive_id, ...signed] : ["create1", ...signed];
    let grant: string | undefined;
    if (kind === "rotate") {
      if (!previous || !signer || !approval) return refuseEncryption();
      if (previous_device) {
        // A certificate missing from a snapshot or issued solely to rotate a
        // full list can verify this replacement without ever becoming active.
        if (previous_device.id !== uuidArg(signer)) return refuseEncryption();
        await verifyNewDevice(ctx, previous_device, previous);
        await verifySignature(previous_device.signing_key, statement.join("."), approval);
        await addDevice(ctx, previous_device, nowIso());
      } else {
        const old = requireCurrentSigner(previous, await getByUuid(ctx, "encryption_devices", signer));
        await verifySignature(old.signing_key, statement.join("."), approval);
      }
      grant = previous.history_id;
    } else if (kind === "released") {
      // The missing approval is not replayed. Bind the exact original change,
      // without giving this installation any server-side history pages.
      if (!request_hash || !/^[0-9a-f]{64}$/.test(request_hash)) return refuseEncryption();
      statement.push(request_hash);
    }
    await verifySignature(device.signing_key, statement.join("."), evidence.proof);
    await installVault(ctx, user, account, device, previous, evidence, grant);
  }
}

/** A certificate belonging to a missing signer is part of the agreement
 * alone. Do not add it to the directory or override a known revocation. */
export async function epochSigner(
  ctx: WriterCtx, user: string, archive: string, device: string,
  evidence: Infer<typeof certificate> | undefined, historical = false,
) {
  if (evidence) {
    if (evidence.id !== uuidArg(device)) return refuseEncryption();
    const account = await ctx.db.query("encryption_accounts")
      .withIndex("by_archive_id", q => q.eq("archive_id", archive)).unique();
    if (!account || account.user_id !== user || (!historical && account.superseded_at)) return refuseEncryption();
    await verifyNewDevice(ctx, evidence, account);
    return evidence;
  }
  if (!historical) return activeEncryptionDevice(ctx, user, device, archive);
  const signer = await getByUuid(ctx, "encryption_devices", uuidArg(device));
  if (!signer || signer.archive_id !== archive || signer.user_id !== user) return refuseEncryption();
  return signer;
}

export function witnessSignatures(row: Infer<typeof restoredEpoch>) {
  if (!row.sender_evidence && !row.acceptance_evidence) return [];
  return [row.sender_evidence?.certificate ?? "-", row.acceptance_evidence?.certificate ?? "-"];
}

/** A signed epoch may refer to a retired device. It can only be inserted
 * already ended, under the same two members, as the exact predecessor of
 * the separately verified current agreement. Rejection rolls back all rows. */
export async function repairEpochs(ctx: WriterCtx, pair: Pair, history: Infer<typeof historicalEpoch>[]) {
  if (!history.length || history.length > 32 || pair.epoch) return refuseEncryption();
  const couple = pair.couple.id;
  const last = await ctx.db.query("encryption_epochs")
    .withIndex("by_couple_generation", q => q.eq("couple_id", couple)).order("desc").first();
  let generation = last?.generation ?? 0;
  let prior = last ? await sha256Hex(epochMessage(last)) : "-";
  const records: string[] = [];
  const now = nowIso();
  for (const row of history) {
    const [sender, peer] = row.creator_id === pair.own.user_id ? [pair.own, pair.other] : [pair.other, pair.own];
    if (row.creator_id !== sender.user_id || row.couple_id !== couple || row.predecessor !== prior ||
        row.generation !== ++generation || (row.acceptance === undefined) !== (row.accepted_by === undefined) ||
        uuidArg(row.id) !== row.id || await getByUuid(ctx, "encryption_epochs", row.id)) return refuseEncryption();
    checkPacket(row.envelope, 65_536);
    if (row.acceptance_evidence && !row.accepted_by) return refuseEncryption();
    const device = await epochSigner(
      ctx, sender.user_id, row.creator_archive_id, row.sender_device_id, row.sender_evidence, true,
    );
    const recipient = await ctx.db.query("encryption_accounts")
      .withIndex("by_archive_id", q => q.eq("archive_id", row.partner_archive_id)).unique();
    if (recipient?.user_id !== peer.user_id) return refuseEncryption();
    const message = epochMessage(row);
    await verifySignature(device.signing_key, message, row.signature);
    prior = await sha256Hex(message);
    if (row.accepted_by !== undefined && row.acceptance !== undefined) {
      const other = await epochSigner(
        ctx, peer.user_id, row.partner_archive_id, row.accepted_by, row.acceptance_evidence, true,
      );
      await verifySignature(other.signing_key, ["accept1", prior, other.id].join("."), row.acceptance);
    }
    records.push([prior, row.signature, row.accepted_by ?? "-", row.acceptance ?? "-", ...witnessSignatures(row)].join("."));
    await ctx.db.insert("encryption_epochs", { ...row, created_at: now, ended_at: now });
  }
  return sha256Hex(records.join("."));
}
