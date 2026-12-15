import type { Doc } from "../_generated/dataModel";
import { sha256Hex } from "./crypto";
import { getByUuid, type ReaderCtx } from "./db";
import { encryptionRequired, refuseEncryption, requireSealed } from "./encryption";
import type { GameChatSource } from "./gameChatSubjects";
import { uuidArg } from "./ids";

/** The text and the operation that authorized it. Never put sealed text in the legacy search field. */
export type ThreadContent = {
  id?: string;
  body?: string | null;
  sealed_body?: string;
  body_revision?: string;
  message_auth?: Doc<"thread_messages">["message_auth"];
};

type SendRequest = {
  p_client_operation_id: string;
  p_message_auth?: string;
  p_body?: string | null;
  p_media_asset_ids?: string[] | null;
  p_view_once?: boolean;
};

type Reply = { messageId?: string; answerId?: string; gameResultSource?: GameChatSource };

function replyRoute(reply: Reply): string {
  if (reply.messageId) return `message:${reply.messageId}`;
  if (reply.answerId) return `answer:${reply.answerId}`;
  const source = reply.gameResultSource;
  if (!source) return "";
  return "id" in source
    ? `game:${source.kind}:${source.id}`
    : `game:${source.kind}:${source.couple_id}:${source.game_number}`;
}

async function requireBody(
  ctx: ReaderCtx, userId: string, coupleId: string, id: string, revision: string, text: string, device: string,
) {
  const header = await requireSealed(ctx, text, {
    userId, coupleId, kind: "thread_body", object: id, revision, audience: "s", maxBytes: 4_000 * 4,
  });
  if (header.size === 0 || header.device !== device) return refuseEncryption();
}

/** Check before returning an operation receipt. An empty-body send still needs an approved device.
 * The signed digest covers *ciphertext* and independently normalized routing fields only. */
export async function authorizeThreadSend(
  ctx: ReaderCtx, userId: string, coupleId: string, route: string, args: SendRequest, reply: Reply = {},
): Promise<ThreadContent> {
  const body = args.p_body;
  if (args.p_message_auth === undefined && !body?.trimStart().startsWith("p1.") && !(await encryptionRequired(ctx, userId))) {
    return { body };
  }
  if (!args.p_message_auth || (args.p_media_asset_ids?.length ?? 0) > 10 || (body?.length ?? 0) > 24_000) {
    return refuseEncryption();
  }
  const media = (args.p_media_asset_ids ?? []).map(uuidArg);
  const revision = uuidArg(args.p_client_operation_id);
  const id = media.length ? (await getByUuid(ctx, "media_assets", media[0]))?.reserved_parent_id : revision;
  if (!id) return refuseEncryption();
  // Keep the sender's placement proof through edits. A summary needs only the
  // link digest, and no reader needs the old ciphertext after an edit.
  const links = await sha256Hex([replyRoute(reply), media.join(","), args.p_view_once ? "1" : "0"].join("|"));
  const original = body ? await sha256Hex(body) : "-";
  const object = await sha256Hex([route, id, links, original].join("|"));
  const proof = await requireSealed(ctx, args.p_message_auth, {
    userId, coupleId, kind: "thread_send", object, revision, audience: "s", maxBytes: 1,
  });
  if (proof.size !== 1) return refuseEncryption();
  const message_auth = { proof: args.p_message_auth, route, links, original };
  if (body == null && media.length > 0) return { id, message_auth };
  if (!body) return refuseEncryption();
  await requireBody(ctx, userId, coupleId, id, revision, body, proof.device);
  return { id, message_auth, sealed_body: body, body_revision: revision };
}

/** The proof binds the exact prior revision so replacing an expected version can't replay an edit. */
export async function authorizeThreadEdit(ctx: ReaderCtx, message: Doc<"thread_messages">, args: {
  p_body: string; p_message_auth?: string; p_expected_revision?: string; p_body_revision?: string;
}) {
  if (!message.sealed_body && !args.p_message_auth && !args.p_body.trimStart().startsWith("p1.") &&
      !(await encryptionRequired(ctx, message.sender_user_id))) return null;
  if (!message.message_auth || !args.p_message_auth || !args.p_body_revision || !args.p_expected_revision || args.p_body.length > 24_000) {
    return refuseEncryption();
  }
  const previous = uuidArg(args.p_expected_revision);
  const revision = uuidArg(args.p_body_revision);
  if (previous === revision || (previous !== message.body_revision &&
      (revision !== message.body_revision || message.sealed_body !== args.p_body))) return refuseEncryption();
  const userId = message.sender_user_id;
  const coupleId = message.couple_id;
  const proof = await requireSealed(ctx, args.p_message_auth, {
    userId, coupleId, kind: "thread_edit", object: `${message.id}:${previous}:${await sha256Hex(args.p_body)}`,
    revision, audience: "s", maxBytes: 1,
  });
  if (proof.size !== 1) return refuseEncryption();
  await requireBody(ctx, userId, coupleId, message.id, revision, args.p_body, proof.device);
  return { sealed_body: args.p_body, body_revision: revision };
}
