import type { FunctionArgs, FunctionReturnType } from "convex/server";
import { api } from "./_generated/api";
import { b64, encrypt, freshKey, signingKey, wrappingKey } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { op } from "./media.testing";
import type { ProtectedPair } from "./mediaEncryption.testing";
import { createSignedInUser, grantLifetime, newTest, type TestConvex, type TestUser } from "./test.setup";

// Write the client transcripts independently of the Convex verifier. HPKE packets are opaque to Convex.
const utf8 = new TextEncoder();
const trust = api.encryption;
type Account = FunctionArgs<typeof trust.create_vault>["account"];
type Proposal = FunctionArgs<typeof trust.request_device>["device"];
type Scope = FunctionArgs<typeof trust.request_device>["scope"];
type Request = FunctionReturnType<typeof trust.request_device>;
type Epoch = FunctionArgs<typeof trust.propose_epoch>["epoch"];
type Signer = { sign: (message: string) => Promise<string> };
type Device = Awaited<ReturnType<typeof installation>>;
type Vault = Awaited<ReturnType<typeof makeVault>>;
type Period = { epoch: Epoch; sharedKey: CryptoKey };

export function accountText(a: Omit<Account, "signature" | "backup">) {
  return ["account1", a.user_id, a.archive_id, a.generation, a.predecessor, a.signing_key, a.agreement_key].join(".");
}

function deviceText(d: Proposal) {
  return ["device1", d.user_id, d.archive_id, d.id, d.signing_key, d.agreement_key].join(".");
}

export function challenge(r: Request) {
  return ["request1", r.id, r.user_id, r.archive_id, r.scope, r.approver_id, r.approver_archive_id,
    r.couple_id ?? "-", r.epoch_id ?? "-", r.challenge, Date.parse(r.expires_at), deviceText(r.device), r.commitment].join(".");
}

export function epochText(e: Omit<Epoch, "signature">) {
  return ["epoch1", e.couple_id, e.id, e.generation, e.predecessor, e.creator_id, e.creator_archive_id,
    e.partner_archive_id, e.sender_device_id, e.envelope].join(".");
}

const packet = () => b64(crypto.getRandomValues(new Uint8Array(128)).buffer);
const raw = async (key: CryptoKey) => new Uint8Array(await crypto.subtle.exportKey("raw", key));
const signing = { name: "ECDSA", namedCurve: "P-256" };

async function agreementKey() {
  const pair = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
  return b64(await crypto.subtle.exportKey("raw", pair.publicKey));
}

export async function installation({ user_id, archive_id }: Pick<Account, "user_id" | "archive_id">) {
  const { publicKey, sign } = await signingKey();
  const device = { user_id, archive_id, id: newUuid(), signing_key: publicKey, agreement_key: await agreementKey() };
  return { device, sign };
}

function signer(key: CryptoKey): Signer {
  return { sign: async (message) =>
    b64(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, utf8.encode(message))) };
}

export async function makeVault(
  user: TestUser, previous?: Account, changes: Partial<Pick<Account, "generation" | "predecessor" | "agreement_key">> = {},
) {
  const root = await crypto.subtle.generateKey(signing, true, ["sign", "verify"]);
  const issuer = signer(root.privateKey);
  const fields = {
    user_id: user.userId, archive_id: newUuid(), generation: (previous?.generation ?? 0) + 1,
    predecessor: previous ? await sha256Hex(accountText(previous)) : "-",
    signing_key: b64(await crypto.subtle.exportKey("raw", root.publicKey)), agreement_key: await agreementKey(),
    ...changes,
  };
  // Only the signing key is needed in this synthetic backup to exercise enrollment after recovery.
  const secret = await freshKey();
  const bytes = new Uint8Array(await crypto.subtle.exportKey("pkcs8", root.privateKey));
  const backup = await encrypt(secret, bytes, accountText(fields));
  const signature = await issuer.sign([accountText(fields), backup].join("."));
  const account = { ...fields, backup, signature };
  const phone = await installation(account);
  return { ...user, account, issuer, phone, secret, archiveKey: await freshKey() };
}

export async function recoverIssuer(account: Account, secret: CryptoKey) {
  const bytes = Uint8Array.from(atob(account.backup), (c) => c.charCodeAt(0));
  const clear = await crypto.subtle.decrypt({
    name: "AES-GCM", iv: bytes.slice(0, 12), additionalData: utf8.encode(accountText(account)),
  }, secret, bytes.slice(12));
  return signer(await crypto.subtle.importKey("pkcs8", clear, signing, false, ["sign"]));
}

async function certify(phone: Device, issuer: Signer) {
  return { ...phone.device, certificate: await issuer.sign(deviceText(phone.device)) };
}

export async function creation({ account, phone, issuer }: Vault) {
  const device = await certify(phone, issuer);
  const proof = await phone.sign(["create1", account.signature, device.certificate].join("."));
  return { account, device, proof };
}

export async function begin(phone: Device, scope: Scope) {
  const commitment = b64(crypto.getRandomValues(new Uint8Array(32)).buffer);
  const proof = await phone.sign(["begin1", scope, deviceText(phone.device), commitment].join("."));
  return { device: phone.device, scope, commitment, proof };
}

export async function request(user: TestUser, phone: Device, scope: Scope) {
  return user.as.mutation(trust.request_device, await begin(phone, scope));
}

export async function approval(r: Request, by: Device, history_id?: string) {
  const approval = packet();
  const device_id = by.device.id;
  const fields = ["approve1", challenge(r), device_id, approval];
  if (history_id !== undefined) fields.push(history_id);
  const signature = await by.sign(fields.join("."));
  return { id: r.id, device_id, approval, signature, ...(history_id ? { history_id } : {}) };
}

export async function claim(r: Request, phone: Device, issuer: Signer) {
  const device = await certify(phone, issuer);
  const proof = await phone.sign(["claim1", challenge(r), device.certificate].join("."));
  return { id: r.id, device, proof };
}

export async function replacement(previous: Vault, next: Vault, method: "rotate" | "abandon" | Request) {
  const { account, phone, issuer } = next;
  const device = await certify(phone, issuer);
  const kind = typeof method === "string" ? method : "released";
  const previous_archive_id = previous.account.archive_id;
  const change = ["replace1", kind, previous_archive_id, account.signature, device.certificate].join(".");
  const proof = await phone.sign(typeof method === "string" ? change : [change, await sha256Hex(challenge(method))].join("."));
  const authorization: FunctionArgs<typeof trust.replace_vault>["authorization"] = method === "rotate"
    ? { kind: method, device_id: previous.phone.device.id, signature: await previous.phone.sign(change) }
    : method === "abandon"
      ? { kind: method, previous_archive_id }
      : { kind: "released", request_id: method.id };
  return { account, device, proof, authorization };
}

export async function makePeriod(
  creator: Vault, peer: Vault, coupleId: string, previous?: Period, changes: Partial<Omit<Epoch, "signature">> = {},
) {
  const fields = {
    id: newUuid(), couple_id: coupleId, creator_id: creator.userId, sender_device_id: creator.phone.device.id,
    creator_archive_id: creator.account.archive_id, partner_archive_id: peer.account.archive_id,
    generation: (previous?.epoch.generation ?? 0) + 1,
    predecessor: previous ? await sha256Hex(epochText(previous.epoch)) : "-", envelope: packet(), ...changes,
  };
  const epoch = { ...fields, signature: await creator.phone.sign(epochText(fields)) };
  return { epoch, sharedKey: await freshKey() };
}

export async function acceptance({ epoch }: Period, phone: Device) {
  const device_id = phone.device.id;
  const signature = await phone.sign(["accept1", await sha256Hex(epochText(epoch)), device_id].join("."));
  return { id: epoch.id, device_id, signature };
}

export async function activate(creator: Vault, peer: Vault, period: Period) {
  await creator.as.mutation(trust.propose_epoch, { epoch: period.epoch });
  await peer.as.mutation(trust.accept_epoch, await acceptance(period, peer.phone));
}

export async function provision(t: TestConvex) {
  const user = await makeVault(await createSignedInUser(t));
  await user.as.mutation(trust.create_vault, await creation(user));
  return user;
}

export async function pair(creator: TestUser, peer: TestUser) {
  const invite = await creator.as.mutation(api.pairing.create_pairing_invite, op());
  const joined = await peer.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: invite.invite_code });
  if (!joined.couple_id) throw new Error(joined.refusal ?? "Pairing failed");
  return joined.couple_id;
}

export async function paired({ accepted = true } = {}) {
  const t = newTest({ enforceLimits: true });
  const alice = await provision(t);
  const bob = await provision(t);
  await grantLifetime(t, alice.userId);
  const coupleId = await pair(alice, bob);
  const period = await makePeriod(alice, bob, coupleId);
  if (accepted) await activate(alice, bob, period);
  return { t, alice, bob, coupleId, period };
}

/** A vault as `protectedUpload` takes it, sealing for `period`. */
export function protectedMember(owner: Vault, period: Period): ProtectedPair["alice"] {
  return {
    ...owner, archiveId: owner.account.archive_id, deviceId: owner.phone.device.id,
    root: { publicKey: owner.account.signing_key, sign: owner.issuer.sign },
    device: { publicKey: owner.phone.device.signing_key, sign: owner.phone.sign },
    seal: (kind, id, revision, text, audience = "s") => signedItem(owner, period, kind, id, revision, text, audience),
  };
}

export async function signedItem(
  user: Vault, { epoch, sharedKey }: Period, kind: string, object: string, revision: string, value: string,
  audience: "s" | "g" | "p", phone = user.phone,
) {
  const personal = audience === "p";
  const header = ["p1", audience, user.userId, personal ? "-" : epoch.couple_id, personal ? "-" : epoch.id,
    phone.device.id, user.account.archive_id,
    kind, object, revision].join(".");
  const key = await freshKey();
  const bytes = await raw(key);
  const owner = await encrypt(user.archiveKey, bytes, header + ".owner");
  const shared = personal ? "-" : await encrypt(await wrappingKey(sharedKey, header), bytes, header + ".shared");
  const body = await encrypt(key, utf8.encode(value), header + ".body");
  const text = [header, owner, shared, body].join(".");
  return text + "." + await phone.sign(text);
}

export async function note(user: Vault, period: Period, phone = user.phone) {
  const operation = op();
  const p_text = await signedItem(
    user, period, "note", user.userId, operation.p_client_operation_id, "trust-note-" + newUuid(), "s", phone,
  );
  return { ...operation, p_text };
}
