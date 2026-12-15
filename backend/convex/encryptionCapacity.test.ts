import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import {
  accountText, approval, claim, creation, installation, makeVault, paired, recoverIssuer, replacement, request,
} from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { failure } from "./media.testing";
import type { TestUser } from "./test.setup";

type Vault = Awaited<ReturnType<typeof makeVault>>;
type Certificate = Awaited<ReturnType<typeof claim>>["device"];
const directory = (user: TestUser) => user.as.query(api.encryption.directory_state, {});

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-encryption-capacity");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function denied(call: Promise<unknown>) {
  expect(await failure(call)).toMatchObject({ code: "42501" });
}

async function rotation(previous: Vault, next: Vault, previous_device: Certificate) {
  const { account, device, proof, authorization } = await replacement(previous, next, "rotate");
  if (authorization.kind !== "rotate") throw new Error("Missing rotation authorization");
  const evidence = {
    kind: authorization.kind, device_id: device.id, proof,
    previous_device_id: authorization.device_id, previous_signature: authorization.signature,
  };
  return { account, device, evidence, previous_device };
}

async function signed(record: Awaited<ReturnType<typeof rotation>>, next: Vault) {
  const { account, device, previous_device, evidence } = record;
  const digest = await sha256Hex([
    await sha256Hex(accountText(account)), account.signature, device.certificate, evidence.kind, evidence.proof,
    evidence.previous_device_id, evidence.previous_signature, "-", previous_device.certificate,
  ].join("."));
  return { records: [record], proof: await next.issuer.sign("repair1." + digest) };
}

function publicAccount({ backup, signature, ...fields }: Vault["account"]) {
  return fields;
}

async function checkRotation({ t, alice, bob }: Awaited<ReturnType<typeof paired>>, next: Vault) {
  const rows = await t.run(ctx => ctx.db.query("encryption_accounts")
    .withIndex("by_user_current", q => q.eq("user_id", alice.userId)).collect());
  const archived = { ...publicAccount(alice.account), superseded_at: expect.any(String) };
  const old = rows.find(row => row.archive_id === alice.account.archive_id);
  expect(old).toMatchObject(archived);
  expect(old).not.toHaveProperty("backup");
  expect(old).not.toHaveProperty("signature");
  expect(rows.filter(row => !row.superseded_at)).toMatchObject([next.account]);

  const { account, epochs } = await directory(alice);
  expect(account.accounts).toHaveLength(2);
  expect(account.accounts).toEqual(expect.arrayContaining([archived, next.account]));
  expect(account.devices.filter(d => !d.revoked_at)).toMatchObject([next.phone.device]);
  expect(epochs).toMatchObject([{ ended_at: expect.any(String) }]);
  const { partner } = await directory(bob);
  expect(partner?.accounts).toHaveLength(2);
  expect(partner?.accounts).toEqual(expect.arrayContaining([archived, publicAccount(next.account)]));
  expect(partner?.devices).toEqual(account.devices);
  expect(partner).not.toHaveProperty("installation");
  return account;
}

test("an ordinary signed rotation retains public history and only the current backup", async () => {
  const pair = await paired();
  const { alice } = pair;
  const next = await makeVault(alice, alice.account);
  const command = await replacement(alice, next, "rotate");
  await alice.as.mutation(api.encryption.replace_vault, command);
  await denied(alice.as.mutation(api.encryption.replace_vault, command));
  await checkRotation(pair, next);
});

test("a full archive accepts a recovered signer only as retired evidence for one rotation", async () => {
  const pair = await paired();
  const { alice, bob } = pair;
  const issuer = await recoverIssuer(alice.account, alice.secret);
  for (let i = 1; i < 32; i++) {
    vi.setSystemTime(Date.now() + 86_400_000);
    const phone = await installation(alice.account);
    const pending = await request(alice, phone, "personal");
    await alice.as.mutation(api.encryption.enroll_device, await claim(pending, phone, issuer));
  }
  const phone = await installation(alice.account);
  const pending = await request(alice, phone, "personal");
  const enrollment = await claim(pending, phone, issuer);
  await denied(alice.as.mutation(api.encryption.enroll_device, enrollment));
  const full = await directory(alice);
  expect(full.account.devices.filter(d => !d.revoked_at)).toHaveLength(32);

  const next = await makeVault(alice, alice.account);
  const recovered = { ...alice, phone, issuer };
  await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(recovered, next, "rotate")));
  const receipt = await rotation(recovered, next, enrollment.device);
  const command = await signed(receipt, next);
  const restore = (args: typeof command) => alice.as.mutation(api.encryption.restore_archives, args);
  const foreign = await claim(pending, phone, bob.issuer);
  await denied(restore(await signed({ ...receipt, previous_device: foreign.device }, next)));
  const duplicate = { ...phone, device: { ...phone.device, agreement_key: alice.phone.device.agreement_key } };
  const reused = await creation({ ...recovered, phone: duplicate });
  await denied(restore(await signed({ ...receipt, previous_device: reused.device }, next)));
  for (const field of ["previous_signature", "proof"]) {
    const evidence = { ...receipt.evidence, [field]: command.proof };
    await denied(restore(await signed({ ...receipt, evidence }, next)));
  }
  await denied(restore({ ...command, proof: receipt.evidence.proof }));
  expect(await directory(alice)).toEqual(full);

  const other = { ...recovered, phone: await installation(alice.account) };
  const fork = await makeVault(alice, alice.account);
  const competing = await rotation(other, fork, (await creation(other)).device);
  await restore(command);
  await denied(restore(command));
  await denied(restore(await signed(competing, fork)));
  await denied(alice.as.mutation(api.encryption.enroll_device, enrollment));
  const account = await checkRotation(pair, next);
  expect(account.installation).toEqual(receipt.evidence);
  const retired = account.devices.filter(d => d.revoked_at);
  expect(retired).toHaveLength(33);
  for (const certificate of [...full.account.devices, enrollment.device]) {
    expect(retired).toContainEqual(expect.objectContaining(certificate));
  }
  const another = await installation(next.account);
  const fresh = await request(next, another, "personal");
  await denied(next.as.mutation(api.encryption.approve_device, await approval(fresh, phone)));
  await next.as.mutation(api.encryption.approve_device, await approval(fresh, next.phone));
  await next.as.mutation(api.encryption.enroll_device, await claim(fresh, another, next.issuer));
});
