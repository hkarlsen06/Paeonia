import { createCouple, newTest, type TestCouple, type TestUser } from "./test.setup";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";

const algorithm = { name: "ECDSA", namedCurve: "P-256" };
const utf8 = new TextEncoder();
export function b64(data: ArrayBuffer) {
  return btoa(String.fromCharCode(...new Uint8Array(data)));
}

export async function signingKey() {
  const key = await crypto.subtle.generateKey(algorithm, true, ["sign", "verify"]);
  const publicKey = b64(await crypto.subtle.exportKey("raw", key.publicKey));
  async function sign(message: string) {
    return b64(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key.privateKey, utf8.encode(message)));
  }
  return { publicKey, sign };
}

export async function encrypt(key: CryptoKey, plaintext: Uint8Array, aad: string) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encrypted = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: utf8.encode(aad) }, key, plaintext as BufferSource,
  );
  const bytes = new Uint8Array(12 + encrypted.byteLength);
  bytes.set(iv);
  bytes.set(new Uint8Array(encrypted), 12);
  return b64(bytes.buffer);
}

export const freshKey = () => crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt"]);

/** A released history key must not open gated items or transient frames. */
export async function wrappingKey(epochKey: CryptoKey, header: string): Promise<CryptoKey> {
  const [, audience, , , epoch, , , kind] = header.split(".");
  const material = await crypto.subtle.importKey(
    "raw", await crypto.subtle.exportKey("raw", epochKey), "HKDF", false, ["deriveKey"],
  );
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", utf8.encode(header)));
  const hash = Array.from(digest, (value) => value.toString(16).padStart(2, "0")).join("");
  const scope = audience === "g" || audience === "ig" ? "gate." + hash
    : kind === "live_frame" || kind === "call_signal" ? "live" : "shared";
  const info = utf8.encode("no.paeonia.p1." + scope + "." + epoch);
  return crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(), info }, material,
    { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"],
  );
}

/** The `p_reader` proof an owner's phone signs to read `route` in the couple's period. */
export async function readerProof(
  owner: { userId: string; account: { archive_id: string }; phone: { device: { id: string }; sign: (text: string) => Promise<string> } },
  coupleId: string, epochId: string, route: string,
) {
  const text = ["read1", owner.userId, owner.account.archive_id, owner.phone.device.id, coupleId, epochId, route].join(".");
  return { p_reader: `${text}.${await owner.phone.sign(text)}` };
}

/** What each envelope `seal` produced holds, so a test can compare a read back to what it wrote. */
const sealedPlaintext = new Map<string, string>();
export const unsealed = <T>(value: T): T => (typeof value === "string" ? (sealedPlaintext.get(value) ?? value) : value) as T;

/** Independent WebCrypto writer for tests that exercise the real Convex verifier. */
export async function encryptedPair() {
  const t = newTest();
  return await enrollPair(t, await createCouple(t));
}

/** Gives one user keys and a device, and a `seal` for the couple `scope` names (`audience` "p" needs no couple). */
async function enrollMember(
  t: ReturnType<typeof newTest>, user: TestUser, scope: { coupleId: string; epoch: string; shared: CryptoKey },
) {
  const { coupleId, epoch, shared } = scope;
  const { userId } = user;
  const root = await signingKey();
  const device = await signingKey();
  const agreement = (await signingKey()).publicKey;
  const archive = await freshKey();
  const archiveId = newUuid();
  const deviceId = newUuid();
  const certificate = await root.sign(["device1", userId, archiveId, deviceId, device.publicKey, agreement].join("."));
  const created_at = nowIso();
  await t.run(async (ctx) => {
    await ctx.db.insert("encryption_accounts", {
      user_id: userId, archive_id: archiveId, signing_key: root.publicKey, agreement_key: agreement,
      generation: 1, predecessor: "-", backup: "fixture", signature: "fixture", created_at,
    });
    await ctx.db.insert("encryption_devices", {
      user_id: userId, archive_id: archiveId, id: deviceId, signing_key: device.publicKey,
      agreement_key: agreement, certificate, created_at,
    });
  });
  async function seal(
    kind: string, object: string, revision: string, plaintext: string, audience: "s" | "p" | "g" = "s",
  ) {
    const privateOnly = audience === "p";
    const header = ["p1", audience, userId, privateOnly ? "-" : coupleId, privateOnly ? "-" : epoch,
      deviceId, archiveId, kind, object.toLowerCase(), revision.toLowerCase()].join(".");
    const key = await freshKey();
    const raw = new Uint8Array(await crypto.subtle.exportKey("raw", key));
    const owner = await encrypt(archive, raw, header + ".owner");
    const wrapped = privateOnly ? "-" : await encrypt(await wrappingKey(shared, header), raw, header + ".shared");
    const body = await encrypt(key, utf8.encode(plaintext), header + ".body");
    const unsigned = [header, owner, wrapped, body].join(".");
    const envelope = unsigned + "." + await device.sign(unsigned);
    sealedPlaintext.set(envelope, plaintext);
    return envelope;
  }
  return { ...user, seal, archiveId, deviceId, root, device };
}

/** Enrolls a user who has no couple yet, like an inviter on their first day. Its `seal` writes `p` (private) envelopes. */
export async function enrollSolo(t: ReturnType<typeof newTest>, user: TestUser) {
  return await enrollMember(t, user, { coupleId: "-", epoch: "-", shared: await freshKey() });
}

/** Enrolls an existing test couple: both partners get keys, devices and an accepted epoch, and `seal`. */
export async function enrollPair(t: ReturnType<typeof newTest>, couple: TestCouple) {
  const { first, second, coupleId, pairId } = couple;
  const epoch = newUuid();
  const shared = await freshKey();
  const member = (user: TestUser) => enrollMember(t, user, { coupleId, epoch, shared });
  const alice = await member(first);
  const bob = await member(second);
  await t.run(async (ctx) => {
    await ctx.db.insert("encryption_epochs", {
      generation: 1, predecessor: "-", id: epoch, couple_id: coupleId, creator_id: alice.userId, creator_archive_id: alice.archiveId,
      partner_archive_id: bob.archiveId, sender_device_id: alice.deviceId, envelope: "fixture",
      signature: "fixture", created_at: nowIso(), accepted_by: bob.deviceId, acceptance: "fixture",
    });
  });
  return { t, alice, bob, coupleId, pairId, epoch };
}
