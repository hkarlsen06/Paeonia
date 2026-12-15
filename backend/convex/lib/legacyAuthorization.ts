import { findCurrentCouple } from "./access";
import { assertNoPendingAccountDeletion } from "./accountDeletion";
import { requireUserId } from "./auth";
import type { ReaderCtx } from "./db";
import { encryptionAccount, refuseEncryption, requireSealed, sealedHeader } from "./encryption";
import { checkedPair } from "./encryptionTrust";
import type { ImportScope } from "./legacySource";

/** This short-lived signature grants no permission independent of a current session,
 * active installation, enrollment stage and revalidated source ownership. */
export async function requireImportScope(
  ctx: ReaderCtx, proof: string, action: string, opening = false,
): Promise<ImportScope> {
  const userId = await requireUserId(ctx);
  await assertNoPendingAccountDeletion(ctx, userId);
  const account = await encryptionAccount(ctx, userId);
  if (!account || !(account.import_phase === "active" || (opening && account.import_phase === "offered"))) {
    return refuseEncryption();
  }
  if (proof.length > 1_024) return refuseEncryption();
  const { revision, device, epoch } = sealedHeader(proof);
  if (!/^[0-9]{13}$/.test(revision) || Math.abs(Date.now() - Number(revision)) > 300_000) return refuseEncryption();
  const couple = await findCurrentCouple(ctx, userId);
  const pair = couple ? await checkedPair(ctx, userId) : null;
  if (pair && !pair.epoch?.accepted_by) return refuseEncryption();
  const coupleId = pair?.couple.id ?? null;
  if (!opening && (!account.import_progress || account.import_progress.couple_id !== (coupleId ?? undefined) ||
      account.import_progress.epoch_id !== (epoch ?? undefined) || account.import_progress.device !== device)) {
    return refuseEncryption();
  }
  await requireSealed(ctx, proof, {
    userId, coupleId, kind: "legacy_import", object: action, revision, audience: coupleId ? "s" : "p", maxBytes: 0,
  });
  return { userId, coupleId, partnerId: pair?.other.user_id ?? null };
}
