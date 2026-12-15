import { type ObjectType, type PropertyValidators, v } from "convex/values";
import { type MutationCtx, query, type QueryCtx } from "../_generated/server";
import { findCurrentCouple } from "./access";
import { requireUserId } from "./auth";
import {
  activeEncryptionDevice, currentEncryptionEpoch, encryptionAccount, encryptionRequired, refuseEncryption, verifySignature,
} from "./encryption";
import { mutation } from "./functions";
import { withholdLegacyContent } from "./legacyFeeds";
import { withholdLegacyGameContent } from "./legacyGameFeeds";

/**
 * Before the first replacement, no retired installation has any epoch keys.
 * Afterwards a still-signed-in old phone may have the key for a letter which
 * only arrives tomorrow. Check the new device and mutual approval in the same
 * transaction as the read. Convex also reruns a subscription on revocation.
 *
 * This is a reader check, not a write signature. It binds one endpoint for
 * the life of an approval. Object authorization, release rules and signatures
 * on the actual write still run inside the handler.
 */
async function checkReader(ctx: QueryCtx, route: string, proof: unknown) {
  const userId = await requireUserId(ctx);
  const owner = await encryptionAccount(ctx, userId);
  if (proof === undefined && (!owner || owner.generation === 1)) {
    return !!owner || await encryptionRequired(ctx, userId);
  }
  if (!owner || typeof proof !== "string" || proof.length > 512) return refuseEncryption();
  const [version, user, archive, device, couple, epoch, path, signature, extra] = proof.split(".", 9);
  if (extra !== undefined || version !== "read1" || user !== userId || path !== route ||
    archive !== owner.archive_id || !device || !signature) return refuseEncryption();
  const verified = await activeEncryptionDevice(ctx, userId, device, archive);
  const current = await findCurrentCouple(ctx, userId);
  if (current) {
    if (current.id !== couple) return refuseEncryption();
    const active = await currentEncryptionEpoch(ctx, couple);
    if (!active?.accepted_by || active.id !== epoch ||
      (active.creator_id === userId ? active.creator_archive_id : active.partner_archive_id) !== archive) {
      return refuseEncryption();
    }
  } else if (couple !== "-" || epoch !== "-") {
    return refuseEncryption();
  }
  await verifySignature(verified.signing_key, proof.slice(0, proof.lastIndexOf(".")), signature);
  return true;
}

type Definition<C, A extends PropertyValidators, R> = {
  args: A;
  handler: (ctx: C, args: ObjectType<A>) => R;
};

function withReader<C extends QueryCtx, A extends PropertyValidators, R>(route: string, def: Definition<C, A, R>) {
  const args = { ...def.args, p_reader: v.optional(v.string()) };
  return {
    args,
    handler: async (ctx: C, input: ObjectType<typeof args>) => {
      const { p_reader, ...payload } = input as Record<string, unknown>;
      const encrypted = await checkReader(ctx, route, p_reader);
      // Strip the extra field before the feature calculates its canonical
      // operation digest or stores a retry. No signature is persisted there.
      const result = await def.handler(ctx, payload as ObjectType<A>);
      if (!encrypted) return result;
      return withholdLegacyGameContent(route, withholdLegacyContent(route, result)) as Awaited<R>;
    },
  };
}

export function readerQuery<A extends PropertyValidators, R>(route: string, def: Definition<QueryCtx, A, R>) {
  return query(withReader(route, def));
}

export function readerMutation<A extends PropertyValidators, R>(route: string, def: Definition<MutationCtx, A, R>) {
  return mutation(withReader(route, def));
}
