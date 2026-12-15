import { getCurrentEntitledCoupleId } from "./access";
import { sha256Hex } from "./crypto";
import { getByUuid, type ReaderCtx } from "./db";
import { encryptionRequired, refuseEncryption, requireSealed, sealedHeader } from "./encryption";
import { mediaDescription, requireMediaProtection } from "./mediaEncryption";

export type ProtectedAnswer = {
  answer_revision: string;
  answer_topic_id?: string;
  sealed_text?: string;
  sealed_partner_choice?: string;
  sealed_option_choice?: string;
};

const fields = new Set([
  "answer_id", "text", "partner_choice_user_id", "option_choice",
  "media_asset_ids", "media_accessibility_text", "media_proof",
]);

// Never pass arbitrary content from v.any() to the legacy UUID parser, which echoes its input.
function identifier(value: unknown): string {
  if (typeof value !== "string" || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value)) {
    return refuseEncryption();
  }
  return value.toLowerCase();
}

/**
 * Check signatures before idempotency, including a retry after device or relationship revocation.
 * A topic can be started by either phone, so both sign its question id, not their proposed instance ids.
 */
export async function verifyAnswerProtection(
  ctx: ReaderCtx, userId: string, body: Record<string, unknown>, revision: string,
  target: { instanceId: string } | { questionId: string },
): Promise<ProtectedAnswer | undefined> {
  if (!(await encryptionRequired(ctx, userId))) {
    if (body.media_proof !== undefined ||
        Object.values(body).some((value) => typeof value === "string" && value.trimStart().startsWith("p1."))) {
      return refuseEncryption();
    }
    return undefined;
  }
  if (Object.keys(body).some((key) => !fields.has(key))) return refuseEncryption();
  const answerId = identifier(body.answer_id);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const object = `${answerId}:${"questionId" in target ? target.questionId : target.instanceId}`;
  const expected = { userId, coupleId, object, revision, audience: "g" as const };
  const signers = new Set<string>();
  async function field(value: unknown, kind: string, maxBytes: number, exact = false) {
    if (value === undefined) return undefined;
    if (typeof value !== "string") return refuseEncryption();
    const { device, size } = await requireSealed(ctx, value, { ...expected, kind, maxBytes });
    signers.add(device);
    if (size === 0 || (exact && size !== maxBytes)) return refuseEncryption();
    return value;
  }
  const [text, partner, option] = await Promise.all([
    field(body.text, "daily_text", 8_000),
    field(body.partner_choice_user_id, "daily_partner", 36, true),
    field(body.option_choice, "daily_option", 1, true),
  ]);
  const media = body.media_asset_ids ?? [];
  if (!Array.isArray(media) || media.length > 10) return refuseEncryption();
  const ids = media.map(identifier);
  if (new Set(ids).size !== ids.length) return refuseEncryption();
  if (body.media_accessibility_text !== undefined) {
    if (ids.length !== 1 || typeof body.media_accessibility_text !== "string") return refuseEncryption();
    await mediaDescription(ctx, body.media_accessibility_text, { userId, coupleId, object: answerId, revision, encrypted: true });
    signers.add(sealedHeader(body.media_accessibility_text).device);
  }
  if (ids.length > 0) {
    // The file descriptor names its parent answer, but only the author can say which question it answers.
    if (typeof body.media_proof !== "string") return refuseEncryption();
    const proof = await requireSealed(ctx, body.media_proof, {
      ...expected, kind: "daily_media", revision: `${revision}:${await sha256Hex(ids.join(":"))}`, maxBytes: 1,
    });
    if (proof.size !== 1) return refuseEncryption();
    signers.add(proof.device);
    for (const id of ids) {
      const asset = await getByUuid(ctx, "media_assets", id);
      if (!asset || asset.owner_user_id !== userId || asset.couple_id !== coupleId ||
          asset.reserved_parent_kind !== "daily_answer_media" || asset.reserved_parent_id !== answerId) {
        return refuseEncryption();
      }
      await requireMediaProtection(ctx, userId, asset);
    }
  } else if (body.media_proof !== undefined) {
    return refuseEncryption();
  }
  // All parts of one submission must come from the same approved installation.
  if (signers.size !== 1) return refuseEncryption();
  return {
    answer_revision: revision, answer_topic_id: "questionId" in target ? target.questionId : undefined,
    sealed_text: text, sealed_partner_choice: partner, sealed_option_choice: option,
  };
}
