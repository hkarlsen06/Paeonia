import { v } from "convex/values";
import { resumeAfterKeyChange } from "./lib/gameEpoch";
import { query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { findCurrentCouple, hasRelationshipBlock, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./lib/db";
import {
  activeEncryptionDevice, currentOwnerBackup, decoded, encryptionAccount, refuseEncryption, verifySignature,
} from "./lib/encryption";
import { approvalScope, certificate, installation } from "./lib/encryptionTables";
import {
  archiveReceipt, epochSigner, historicalEpoch, repairAccounts, repairEpochs, restoredEpoch, witnessSignatures,
} from "./lib/encryptionRestore";
import {
  addDevice, challengeMessage, checkedPair, checkedRequest, checkPacket, checkPublicKeys,
  deviceMessage, epochFields, epochMessage, installVault, newRequest, vault, verifyNewDevice,
} from "./lib/encryptionTrust";
import { sha256Hex } from "./lib/crypto";
import { uuidArg } from "./lib/ids";
import { nowIso } from "./lib/time";
import { privateInviteForDirectory } from "./lib/privateInvites";
import { revokeLiveRooms } from "./liveRelay";

async function userForWrite(ctx: ReaderCtx) {
  const user = await requireUserId(ctx);
  await assertNoPendingAccountDeletion(ctx, user);
  return user;
}

async function directory(ctx: ReaderCtx, userId: string, own: boolean) {
  const accounts = await ctx.db.query("encryption_accounts")
    .withIndex("by_user_current", (q) => q.eq("user_id", userId)).collect();
  const devices = await ctx.db.query("encryption_devices")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId)).collect();
  const current = accounts.find(row => !row.superseded_at);
  // Early approved installations did not retain the request digest. Their
  // signed accounts can still be opened, but cannot prove a restore command.
  const receipt = current?.installation;
  const complete = receipt && (receipt.kind !== "released" || receipt.request_hash !== undefined);
  const signedOut = devices.flatMap((device) => device.signed_out_at ? [device.id] : []);
  return {
    user_id: userId,
    ...(own && signedOut.length ? { signed_out: signedOut } : {}),
    ...(own && complete ? { installation: receipt } : {}),
    ...(own && current?.history_id ? { history_id: current.history_id } : {}),
    ...(own && current?.history_update ? { history_update: current.history_update.receipt } : {}),
    accounts: accounts.map((account) => ({
      user_id: account.user_id, archive_id: account.archive_id, generation: account.generation,
      predecessor: account.predecessor, signing_key: account.signing_key, agreement_key: account.agreement_key,
      ...(account.superseded_at ? { superseded_at: account.superseded_at } :
        own ? currentOwnerBackup(account) : {}),
    })),
    devices: devices.map(({ _id, _creationTime, signed_out_at, ...device }) => device),
  };
}

/** The installation signs this itself, so a login without its keys cannot
 * hide a device. Signing out keeps the keys on that device, so the same
 * person can sign in there again and `resume_device` lists it again. */
async function markSignedOut(
  ctx: WriterCtx, args: { device_id: string; archive_id: string; proof: string }, signedOut: boolean,
) {
  const userId = await userForWrite(ctx);
  const device = await activeEncryptionDevice(ctx, userId, uuidArg(args.device_id), uuidArg(args.archive_id));
  const message = [signedOut ? "signout1" : "resume1", userId, device.archive_id, device.id].join(".");
  await verifySignature(device.signing_key, message, args.proof);
  if (Boolean(device.signed_out_at) !== signedOut) {
    await ctx.db.patch(device._id, { signed_out_at: signedOut ? nowIso() : undefined });
  }
  return null;
}

const presence = { device_id: v.string(), archive_id: v.string(), proof: v.string() };

export const sign_out_device = mutation({
  args: presence,
  handler: (ctx, args) => markSignedOut(ctx, args, true),
});

export const resume_device = mutation({
  args: presence,
  handler: (ctx, args) => markSignedOut(ctx, args, false),
});

/** Discovery only. A client must authenticate these keys independently before using them. */
export const directory_state = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const account = await directory(ctx, userId, true);
    const couple = await findCurrentCouple(ctx, userId);
    const requests = await ctx.db.query("encryption_requests")
      .withIndex("by_approver_time", (q) => q.eq("approver_id", userId).gt("expires_at", nowIso()))
      .order("desc").take(16);
    const current = account.accounts.find((row) => !("superseded_at" in row));
    const pending = requests.filter((row) => !row.approval && !row.consumed_at && !row.declined_at &&
      row.approver_archive_id === current?.archive_id);
    const declined = await declinedRequests(ctx, userId);
    if (!couple || await hasRelationshipBlock(ctx, couple.pair_id)) {
      return {
        account, requests: pending.filter((row) => row.scope === "personal"), epochs: [], declined_requests: declined,
      };
    }
    const members = await listActiveMembers(ctx, couple.id);
    const peer = members.find((item) => item.user_id !== userId);
    if (!peer || members.length !== 2) return refuseEncryption();
    const partner = await directory(ctx, peer.user_id, false);
    const epochs = await ctx.db.query("encryption_epochs")
      .withIndex("by_couple_generation", (q) => q.eq("couple_id", couple.id)).collect();
    const privateInvite = await privateInviteForDirectory(ctx, couple, members, epochs);
    return {
      account, partner, couple_id: couple.id,
      private_invite: privateInvite ?? undefined,
      requests: pending.filter((row) => row.scope === "personal" || row.couple_id === couple.id),
      epochs: epochs.map(({ _id, _creationTime, ...epoch }) => epoch),
      declined_requests: declined,
    };
  },
});

/**
 * The person's own requests that the other device or the partner declined. The asking device
 * reads this from the directory it already watches, so it can say no came back instead of
 * waiting for the code to run out. `newRequest` caps a person at eight requests, so eight rows
 * cover every one that can still be open.
 */
async function declinedRequests(ctx: ReaderCtx, userId: string) {
  const own = await ctx.db.query("encryption_requests")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId)).order("desc").take(8);
  const declined = own.filter((row) => row.declined_at !== undefined).map((row) => row.id);
  return declined.length ? declined : undefined;
}

export const create_vault = mutation({
  args: { account: vault, device: certificate, proof: v.string() },
  handler: async (ctx, { account, device, proof }) => {
    const userId = await userForWrite(ctx);
    if (await encryptionAccount(ctx, userId)) return refuseEncryption();
    await verifySignature(device.signing_key, ["create1", account.signature, device.certificate].join("."), proof);
    await installVault(ctx, userId, account, device, null, { kind: "create", device_id: device.id, proof });
    return null;
  },
});

export const request_device = mutation({
  args: { device: installation, scope: approvalScope, commitment: v.string(), proof: v.string() },
  handler: async (ctx, { device, scope, commitment, proof }) => {
    const userId = await userForWrite(ctx);
    await checkPublicKeys(device, userId);
    if (scope === "history") {
      const installed = await activeEncryptionDevice(ctx, userId, device.id, device.archive_id);
      if (deviceMessage(installed) !== deviceMessage(device)) return refuseEncryption();
    } else if (await getByUuid(ctx, "encryption_devices", device.id)) return refuseEncryption();
    decoded(commitment, 32);
    await verifySignature(device.signing_key, ["begin1", scope, deviceMessage(device), commitment].join("."), proof);
    return await newRequest(ctx, userId, device, scope, commitment);
  },
});

export const device_request = query({
  args: { id: v.string() },
  handler: async (ctx, { id }) => {
    const userId = await requireUserId(ctx);
    const { request } = await checkedRequest(ctx, id);
    if (request.user_id !== userId) return refuseEncryption();
    return request;
  },
});

export const decline_device = mutation({
  args: { id: v.string() },
  handler: async (ctx, { id }) => {
    const userId = await userForWrite(ctx);
    const { request } = await checkedRequest(ctx, id);
    if (request.user_id !== userId && request.approver_id !== userId) return refuseEncryption();
    // Marked rather than deleted, so the asking device sees the decline in its directory.
    // Retention deletes the row once it expires, and until then it counts toward the cap.
    await ctx.db.patch(request._id, { declined_at: nowIso(), approval: undefined });
    return null;
  },
});

/** The approval is an HPKE ciphertext, never an account secret. */
export const approve_device = mutation({
  args: {
    id: v.string(), device_id: v.string(), approval: v.string(), signature: v.string(),
    history_id: v.optional(v.string()),
  },
  handler: async (ctx, { id, device_id, approval, signature, history_id }) => {
    const userId = await userForWrite(ctx);
    const { request } = await checkedRequest(ctx, id);
    if (request.approver_id !== userId || request.approval) return refuseEncryption();
    const device = await activeEncryptionDevice(ctx, userId, uuidArg(device_id), request.approver_archive_id);
    checkPacket(approval, 65_536);
    const fields = ["approve1", challengeMessage(request), device.id, approval];
    if (history_id !== undefined) {
      const part = await ctx.db.query("encryption_history_pages")
        .withIndex("by_grant_page", q => q.eq("grant_id", uuidArg(history_id)).eq("page", 0)).unique();
      if (request.scope === "personal" || part?.request_id !== request.id) return refuseEncryption();
      fields.push(history_id);
    }
    const message = fields.join(".");
    await verifySignature(device.signing_key, message, signature);
    await ctx.db.patch(request._id, { approval, approved_by: device.id, signature, history_id });
    return null;
  },
});

/** An iCloud recovery or a trusted device transfer both prove possession of the account signing key. */
export const enroll_device = mutation({
  args: { id: v.string(), device: certificate, proof: v.string() },
  handler: async (ctx, { id, device, proof }) => {
    const userId = await userForWrite(ctx);
    const { request, account } = await checkedRequest(ctx, id);
    if (request.scope !== "personal" || request.user_id !== userId ||
      deviceMessage(request.device) !== deviceMessage(device)) return refuseEncryption();
    await verifyNewDevice(ctx, device, account);
    await verifySignature(device.signing_key, ["claim1", challengeMessage(request), device.certificate].join("."), proof);
    await addDevice(ctx, device);
    await ctx.db.patch(request._id, { consumed_at: nowIso(), approval: undefined });
    const couple = await findCurrentCouple(ctx, userId);
    if (couple) await revokeLiveRooms(ctx, couple.id);
    return null;
  },
});

/** A replacement retires every certificate in the prior generation, including the approver's.
 * A partner can attest a fresh identity but can never sign for the former personal archive. */
export const replace_vault = mutation({
  args: {
    account: vault, device: certificate, proof: v.string(),
    authorization: v.union(
      v.object({ kind: v.literal("rotate"), device_id: v.string(), signature: v.string() }),
      v.object({ kind: v.literal("released"), request_id: v.string() }),
      v.object({ kind: v.literal("abandon"), previous_archive_id: v.string() }),
    ),
  },
  handler: async (ctx, { account, device, proof, authorization }) => {
    const userId = await userForWrite(ctx);
    const previous = await encryptionAccount(ctx, userId);
    if (!previous) return refuseEncryption();
    const change = ["replace1", authorization.kind, previous.archive_id, account.signature, device.certificate].join(".");
    let proofMessage = change;
    let historyId: string | undefined;
    let requestHash: string | undefined;
    if (authorization.kind === "rotate") {
      historyId = previous.history_id;
      const old = await activeEncryptionDevice(ctx, userId, authorization.device_id, previous.archive_id);
      await verifySignature(old.signing_key, change, authorization.signature);
    } else if (authorization.kind === "released") {
      const { request } = await checkedRequest(ctx, authorization.request_id);
      if (request.user_id !== userId || request.scope !== "released" || !request.approval || !request.approved_by ||
        deviceMessage(request.device) !== deviceMessage(device)) return refuseEncryption();
      await activeEncryptionDevice(ctx, request.approver_id, request.approved_by, request.approver_archive_id);
      historyId = request.history_id;
      requestHash = await sha256Hex(challengeMessage(request));
      proofMessage = [change, requestHash].join(".");
      await ctx.db.patch(request._id, { consumed_at: nowIso(), approval: undefined });
    } else if (authorization.previous_archive_id !== previous.archive_id) {
      return refuseEncryption();
    }
    await verifySignature(device.signing_key, proofMessage, proof);
    await installVault(ctx, userId, account, device, previous, {
      kind: authorization.kind, device_id: device.id, proof,
      ...(requestHash ? { request_hash: requestHash } : {}),
      ...(authorization.kind === "rotate" ? {
        previous_device_id: authorization.device_id, previous_signature: authorization.signature,
      } : {}),
    }, historyId);
    return null;
  },
});

/** Republish a verified suffix atomically. This never consumes a transfer request
 * or re-grants access to a partner's stored history pages. */
export const restore_archives = mutation({
  args: { records: v.array(archiveReceipt), proof: v.string() },
  handler: async (ctx, { records, proof }) => {
    await repairAccounts(ctx, await userForWrite(ctx), records, proof);
    return null;
  },
});

export const propose_epoch = mutation({
  args: { epoch: epochFields },
  handler: async (ctx, { epoch }) => {
    const userId = await userForWrite(ctx);
    const pair = await checkedPair(ctx, userId);
    if (pair.epoch || epoch.couple_id !== pair.couple.id || epoch.creator_id !== userId ||
      pair.own.archive_id !== epoch.creator_archive_id || pair.other.archive_id !== epoch.partner_archive_id ||
      epoch.id !== uuidArg(epoch.id) || await getByUuid(ctx, "encryption_epochs", epoch.id)) return refuseEncryption();
    const previous = await ctx.db.query("encryption_epochs")
      .withIndex("by_couple_generation", (q) => q.eq("couple_id", epoch.couple_id)).order("desc").first();
    if (epoch.generation !== (previous?.generation ?? 0) + 1 ||
      epoch.predecessor !== (previous ? await sha256Hex(epochMessage(previous)) : "-")) return refuseEncryption();
    const sender = await activeEncryptionDevice(ctx, userId, epoch.sender_device_id, epoch.creator_archive_id);
    checkPacket(epoch.envelope, 65_536);
    await verifySignature(sender.signing_key, epochMessage(epoch), epoch.signature);
    await ctx.db.insert("encryption_epochs", { ...epoch, created_at: nowIso() });
    await revokeLiveRooms(ctx, epoch.couple_id);
    return null;
  },
});

export const accept_epoch = mutation({
  args: { id: v.string(), device_id: v.string(), signature: v.string() },
  handler: async (ctx, { id, device_id, signature }) => {
    const userId = await userForWrite(ctx);
    const { own, other, epoch } = await checkedPair(ctx, userId);
    if (!epoch || epoch.id !== uuidArg(id) || epoch.accepted_by || epoch.creator_id !== other.user_id ||
      epoch.partner_archive_id !== own.archive_id || epoch.creator_archive_id !== other.archive_id) return refuseEncryption();
    const device = await activeEncryptionDevice(ctx, userId, device_id, own.archive_id);
    await activeEncryptionDevice(ctx, other.user_id, epoch.sender_device_id, other.archive_id);
    const message = ["accept1", await sha256Hex(epochMessage(epoch)), device.id].join(".");
    await verifySignature(device.signing_key, message, signature);
    await ctx.db.patch(epoch._id, { accepted_by: device.id, acceptance: signature });
    await resumeAfterKeyChange(ctx, epoch, [own, other]);
    await revokeLiveRooms(ctx, epoch.couple_id);
    return null;
  },
});

/** An approved device can re-present an exact, mutually signed epoch lost in
 * a restore. An ended row, another active epoch or a new membership wins. */
export const restore_epoch = mutation({
  args: {
    epoch: restoredEpoch, accepted_by: v.string(), acceptance: v.string(), device_id: v.string(), proof: v.string(),
    history: v.optional(v.array(historicalEpoch)),
  },
  handler: async (ctx, { epoch, accepted_by, acceptance, device_id, proof, history }) => {
    const userId = await userForWrite(ctx);
    const pair = await checkedPair(ctx, userId);
    const [creator, recipient] = epoch.creator_id === userId ? [pair.own, pair.other] : [pair.other, pair.own];
    if (epoch.couple_id !== pair.couple.id || epoch.creator_id !== creator.user_id ||
        epoch.creator_archive_id !== creator.archive_id || epoch.partner_archive_id !== recipient.archive_id ||
        uuidArg(epoch.id) !== epoch.id || pair.epoch?.accepted_by != null || pair.epoch?.acceptance != null) {
      return refuseEncryption();
    }
    checkPacket(epoch.envelope, 65_536);
    const [author, peer, restorer] = await Promise.all([
      epochSigner(ctx, creator.user_id, creator.archive_id, epoch.sender_device_id, epoch.sender_evidence),
      epochSigner(ctx, recipient.user_id, recipient.archive_id, accepted_by, epoch.acceptance_evidence),
      activeEncryptionDevice(ctx, userId, device_id, pair.own.archive_id),
    ]);
    const message = epochMessage(epoch);
    const hash = await sha256Hex(message);
    await verifySignature(author.signing_key, message, epoch.signature);
    await verifySignature(peer.signing_key, ["accept1", hash, peer.id].join("."), acceptance);
    const fields = ["restore1", hash, peer.id, acceptance, restorer.id];
    if (history) {
      if (pair.epoch) return refuseEncryption();
      fields.push(await repairEpochs(ctx, pair, history));
    }
    fields.push(...witnessSignatures(epoch));
    await verifySignature(restorer.signing_key, fields.join("."), proof);
    if (pair.epoch) {
      if (epochMessage(pair.epoch) !== message || pair.epoch.signature !== epoch.signature) return refuseEncryption();
      await ctx.db.patch(pair.epoch._id, {
        accepted_by, acceptance,
        sender_evidence: epoch.sender_evidence, acceptance_evidence: epoch.acceptance_evidence,
      });
    } else {
      const prior = await ctx.db.query("encryption_epochs")
        .withIndex("by_couple_generation", q => q.eq("couple_id", epoch.couple_id)).order("desc").first();
      if (epoch.generation !== (prior?.generation ?? 0) + 1 ||
          epoch.predecessor !== (prior ? await sha256Hex(epochMessage(prior)) : "-") ||
          await getByUuid(ctx, "encryption_epochs", epoch.id)) return refuseEncryption();
      await ctx.db.insert("encryption_epochs", { ...epoch, accepted_by, acceptance, created_at: nowIso() });
    }
    // State such as a location consent came from the snapshot. The restored
    // intermediate signatures describe history, never a renewal of that consent.
    await resumeAfterKeyChange(ctx, history?.[0] ?? epoch, [pair.own, pair.other]);
    await revokeLiveRooms(ctx, epoch.couple_id);
    return null;
  },
});
