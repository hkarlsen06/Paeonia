/**
 * The plaintext gate of an encrypted room. A ticket that names an epoch (`ep`, from `signLiveTicket` in
 * backend/convex/lib/liveTicket.ts) belongs to an account that must encrypt, and its socket may send
 * only frames sealed by its own user for its couple, that epoch and its room. The relay holds no key, so
 * it cannot check the signature or open the frame. The phones do that (`LiveFrameSeal`,
 * `CallSignalSeal`). The gate makes sure an encrypted account never sends a readable frame through the
 * relay, by a bug, an old build or a downgrade, and that a frame cannot name another couple, epoch or
 * room.
 *
 * A frame is the sealed text `p1.s.<author>.<couple>.<epoch>.<device>.<archive>.<kind>.<object>.<revision>.
 * <owner wrap>.<shared wrap>.<body>.<signature>` (backend/convex/lib/encryption.ts), with the kind
 * `live_frame`, the room's channel as object (`canvas` for the widget room) and `<session>:<sequence>` as
 * revision. A call's frame is `{"call":{"call_id":"<uuid>","sealed":"<sealed text>"}}` with the kind
 * `call_signal` and the call as object, which `CallSignalSeal` already seals, so it is not sealed again.
 * The text `ping` passes, which the room answers and never forwards.
 */
export type SealedSocket = { userId: string; coupleId: string; epochId: string; channel?: string };

export const LIVE_FRAME_KIND = "live_frame";
export const CALL_SIGNAL_KIND = "call_signal";
/** The object of a frame in the widget canvas room, which has no channel. */
export const CANVAS_OBJECT = "canvas";

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const anyCaseUuid = /^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$/;
const revision = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}:[1-9][0-9]{0,15}$/;
/** 60 bytes in padded standard base64. */
const wrap = /^[A-Za-z0-9+/]{80}$/;
/** 64 bytes in padded standard base64. */
const signature = /^[A-Za-z0-9+/]{86}==$/;
/**
 * The standard base64 alphabet is the characters from `+` to `z` except these. A class of one range
 * and `indexOf` are the fastest scans V8 has: a class of several ranges takes about five times as long.
 */
const outsideBase64Range = /[^+-z]/;
const inRangeNotBase64 = [",", "-", ".", ":", ";", "<", "=", ">", "?", "@", "[", "\\", "]", "^", "_", "`"];
/** At least the 28 bytes of an AES-GCM nonce and tag, in padded standard base64. */
const MIN_BODY_CHARS = 40;
/**
 * Everything before the body: twelve dots and twelve short fields, the longest being the two wraps
 * of 80 characters. A frame whose body does not start within this is refused unread.
 */
const MAX_HEADER_CHARS = 1_024;
/** The fields before the body, each followed by a dot. */
const HEADER_FIELDS = 12;

/**
 * Whether the room may forward `message` from a socket of an encrypted ticket. The room checks the
 * size first (`MAX_MESSAGE_BYTES`), and this reads a frame once: the header within its first
 * `MAX_HEADER_CHARS`, then one scan of the body for a character outside base64, so a whole canvas
 * takes a few milliseconds and a malformed one no longer.
 */
export function admitsFrame(socket: SealedSocket, message: string | ArrayBuffer): boolean {
  if (typeof message !== "string") return false;
  if (socket.channel === "call") {
    const call = callEnvelope(message);
    return call !== null && isSealedFor(call.sealed, socket, CALL_SIGNAL_KIND, call.callId);
  }
  return isSealedFor(message, socket, LIVE_FRAME_KIND, socket.channel ?? CANVAS_OBJECT);
}

function isSealedFor(value: string, socket: SealedSocket, kind: string, object: string): boolean {
  if (!value.startsWith("p1.s.")) return false;
  const header = value.slice(0, MAX_HEADER_CHARS).split(".", HEADER_FIELDS + 1);
  if (header.length !== HEADER_FIELDS + 1) return false;
  const [, , author, couple, epoch, device, archive, frameKind, frameObject, frameRevision, owner, shared] = header;
  const bodyStart = header.slice(0, HEADER_FIELDS).reduce((length, field) => length + field.length + 1, 0);
  const signatureDot = value.lastIndexOf(".");
  if (signatureDot < bodyStart) return false;
  return author === socket.userId.toLowerCase() && couple === socket.coupleId.toLowerCase() &&
    epoch === socket.epochId.toLowerCase() && uuid.test(device) && uuid.test(archive) &&
    frameKind === kind && frameObject === object && revision.test(frameRevision) &&
    wrap.test(owner) && wrap.test(shared) && signature.test(value.slice(signatureDot + 1)) &&
    isPaddedBase64(value.slice(bodyStart, signatureDot));
}

/**
 * Whether `text` is padded standard base64 of at least `MIN_BODY_CHARS`, in scans that neither
 * backtrack nor recurse: a regular expression of repeated groups took 20 to 30 ms on a whole canvas
 * and overflowed the stack on a larger one.
 */
function isPaddedBase64(text: string): boolean {
  if (text.length < MIN_BODY_CHARS || text.length % 4 !== 0) return false;
  const padding = text.endsWith("==") ? 2 : text.endsWith("=") ? 1 : 0;
  const unpadded = padding === 0 ? text : text.slice(0, -padding);
  return !outsideBase64Range.test(unpadded) && inRangeNotBase64.every((character) => !unpadded.includes(character));
}

/** The call and sealed text of a call frame with exactly those keys, or null. */
function callEnvelope(message: string): { callId: string; sealed: string } | null {
  let value: unknown;
  try {
    value = JSON.parse(message);
  } catch {
    return null;
  }
  if (!isRecord(value) || Object.keys(value).length !== 1 || !isRecord(value.call)) return null;
  const call = value.call;
  if (Object.keys(call).length !== 2 || typeof call.call_id !== "string" || typeof call.sealed !== "string") return null;
  if (!anyCaseUuid.test(call.call_id)) return null;
  return { callId: call.call_id.toLowerCase(), sealed: call.sealed };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
