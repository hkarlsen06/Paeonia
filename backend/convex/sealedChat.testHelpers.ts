// Sealed chat sends for the tests whose subject is not the encryption itself. The two dots in the file
// name keep Convex from bundling it.
import type { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import type { ReactionTargetKind } from "./lib/reactions";
import { op } from "./media.testing";

type Member = Awaited<ReturnType<typeof encryptedPair>>["alice"];

/**
 * The arguments every `create_*_thread_with_message` and `send_thread_message` call takes for a sealed
 * body: a fresh operation, the body sealed for it, and the placement proof for `route`
 * (`couple:<couple>`, `thread:<thread>`, `memory:<memory>`, `story:<story>`, `daily:<question>`, `game:<kind>`).
 * `reply` is a `message:<id>` or `answer:<id>` reference when the message replies to one.
 */
export async function sealedSend(
  user: Member, route: string, text = "hello", reply = "", operation: ReturnType<typeof op> = op(),
) {
  const id = operation.p_client_operation_id;
  const body = await user.seal("thread_body", id, id, text);
  const links = await sha256Hex([reply, "", "0"].join("|"));
  const digest = await sha256Hex([route, id, links, await sha256Hex(body)].join("|"));
  return { ...operation, p_body: body, p_message_auth: await user.seal("thread_send", digest, id, "1") };
}

/**
 * The arguments of `set_reaction` for `emoji` sealed for this reaction, or its takeback when `emoji` is null.
 * `kind` is the reaction target kind and `targetId` the thing reacted to.
 */
export async function sealedReaction(user: Member, kind: ReactionTargetKind, targetId: string, emoji: string | null) {
  const operation = op();
  const sealed = await user.seal("reaction", `${kind}:${targetId.toLowerCase()}`, operation.p_client_operation_id, emoji ?? "");
  return { p_kind: kind, p_target_id: targetId, p_emoji: sealed, p_operation: operation };
}

/**
 * The arguments of a message of media, with a caption when `text` is given: the media ids, the caption
 * sealed for the message (named by the first file's reserved parent), and the placement proof for `route`.
 * `media` holds the `assetId` and `parentId` of each upload.
 */
export async function sealedMediaSend(
  user: Member, route: string, media: { assetId: string; parentId: string }[], text?: string,
  options: { viewOnce?: boolean } = {},
) {
  const operation = op();
  const revision = operation.p_client_operation_id;
  const id = media[0].parentId;
  const body = text === undefined ? undefined : await user.seal("thread_body", id, revision, text);
  const links = await sha256Hex(["", media.map((file) => file.assetId).join(","), options.viewOnce ? "1" : "0"].join("|"));
  const digest = await sha256Hex([route, id, links, body ? await sha256Hex(body) : "-"].join("|"));
  return {
    ...operation, p_media_asset_ids: media.map((file) => file.assetId),
    ...(body === undefined ? {} : { p_body: body }), ...(options.viewOnce ? { p_view_once: true } : {}),
    p_message_auth: await user.seal("thread_send", digest, revision, "1"),
  };
}

/**
 * The arguments of `edit_thread_message` that replace a message's text with `text`. `previousRevision` is the
 * `body_revision` the message holds now, and `messageId` the message the sender wrote.
 */
export async function sealedEdit(user: Member, messageId: string, previousRevision: string, text: string) {
  const id = messageId.toLowerCase();
  const revision = crypto.randomUUID();
  const body = await user.seal("thread_body", id, revision, text);
  const object = `${id}:${previousRevision}:${await sha256Hex(body)}`;
  return {
    p_message_id: messageId, p_body: body, p_body_revision: revision, p_expected_revision: previousRevision,
    p_message_auth: await user.seal("thread_edit", object, revision, "1"),
  };
}
