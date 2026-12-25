/**
 * The plaintext gate of an encrypted room. A ticket that names an epoch (`ep`, from `signLiveTicket` in
 * backend/convex/lib/liveTicket.ts) belongs to an account that must encrypt, and its socket may send
 * only frames sealed by its own user for its couple, that epoch and its room. The relay holds no key, so
 * it cannot check the signature or open the frame. The phones do that (`LiveFrameSeal`,
 * `CallSignalSeal`). The gate checks the frame's shape: every character of a message is either part
 * of the sealed header, which must name this socket's user, couple, epoch and room, or base64 where
 * the ciphertext and signature go. So a frame the app did not seal, from a bug, an old build or a
 * downgrade, does not pass, and a frame cannot name another couple, epoch or room. A sender who
 * writes readable text in base64's alphabet where the ciphertext goes does pass the relay, and the
 * partner's phone refuses it, because the signature covers the body.
 *
 * A frame is the sealed text `p1.s.<author>.<couple>.<epoch>.<device>.<archive>.<kind>.<object>.<revision>.
 * <owner wrap>.<shared wrap>.<body>.<signature>` (backend/convex/lib/encryption.ts), with the kind
 * `live_frame`, the room's channel as object (`canvas` for the widget room) and `<session>:<sequence>` as
 * revision. A call's frame is `{"call":{"call_id":"<uuid>","sealed":"<sealed text>"}}` with the kind
 * `call_signal` and the call as object, which `CallSignalSeal` already seals, so it is not sealed again.
 * It must be that text exactly, as Swift's `JSONEncoder` writes it (`callEnvelope`), so the JSON around
 * the sealed text has no room for anything else. The text `ping` passes, which the room answers and
 * never forwards.
 */
export type SealedSocket = { userId: string; coupleId: string; epochId: string; channel?: string };

export const LIVE_FRAME_KIND = "live_frame";
export const CALL_SIGNAL_KIND = "call_signal";
/** The object of a frame in the widget canvas room, which has no channel. */
export const CANVAS_OBJECT = "canvas";

export const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
export const anyCaseUuid = /^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$/;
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

const CALL_OPEN = '{"call":{';
const CALL_CLOSE = "}}";
const CALL_ID_FIRST = '"call_id":"';
const SEALED_FIRST = '"sealed":"';
const THEN_SEALED = '","sealed":"';
const THEN_CALL_ID = '","call_id":"';
const UUID_CHARS = 36;

/**
 * The call and sealed text of a call frame, or null. The frame is the text Swift's `JSONEncoder`
 * writes for a `CallSealedEnvelope`: no whitespace, the two keys once each in either order (the
 * encoder does not fix the order), and `/` written as `\/`. It is matched as text and never parsed,
 * because a JSON parser accepts whitespace, other escapes and a key written twice, and keeps only the
 * last of those, so the relay would forward the readable first one unread.
 */
function callEnvelope(message: string): { callId: string; sealed: string } | null {
  if (!message.startsWith(CALL_OPEN) || !message.endsWith(CALL_CLOSE)) return null;
  const members = message.slice(CALL_OPEN.length, -CALL_CLOSE.length);
  let callId: string;
  let written: string;
  if (members.startsWith(CALL_ID_FIRST)) {
    const idEnd = CALL_ID_FIRST.length + UUID_CHARS;
    if (!members.startsWith(THEN_SEALED, idEnd) || !members.endsWith('"')) return null;
    callId = members.slice(CALL_ID_FIRST.length, idEnd);
    written = members.slice(idEnd + THEN_SEALED.length, -1);
  } else if (members.startsWith(SEALED_FIRST)) {
    const sealedEnd = members.length - 1 - UUID_CHARS - THEN_CALL_ID.length;
    if (sealedEnd < SEALED_FIRST.length || !members.startsWith(THEN_CALL_ID, sealedEnd) || !members.endsWith('"')) return null;
    callId = members.slice(-1 - UUID_CHARS, -1);
    written = members.slice(SEALED_FIRST.length, sealedEnd);
  } else {
    return null;
  }
  if (!anyCaseUuid.test(callId)) return null;
  const sealed = written.includes("\\") ? written.replaceAll("\\/", "/") : written;
  // Any other escape, and a quote that would end the string early.
  if (sealed.includes("\\") || sealed.includes('"')) return null;
  return { callId: callId.toLowerCase(), sealed };
}
