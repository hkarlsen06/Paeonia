// Sealed chat sends for the tests whose subject is not the encryption itself. The two dots in the file
// name keep Convex from bundling it.
import type { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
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
export async function sealedReaction(user: Member, kind: string, targetId: string, emoji: string | null) {
  const operation = op();
  const sealed = await user.seal("reaction", `${kind}:${targetId.toLowerCase()}`, operation.p_client_operation_id, emoji ?? "");
  return { p_kind: kind, p_target_id: targetId, p_emoji: sealed, p_operation: operation };
}
