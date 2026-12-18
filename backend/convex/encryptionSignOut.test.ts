import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { approval, claim, installation, note, paired, request } from "./encryptionTrust.testing";
import { failure } from "./media.testing";
import type { TestUser } from "./test.setup";

const directory = (user: TestUser) => user.as.query(api.encryption.directory_state, {});

async function denied(call: Promise<unknown>) {
  expect(await failure(call)).toMatchObject({ code: "42501" });
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-encryption-sign-out");
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

type Phone = Awaited<ReturnType<typeof installation>>;

async function presence(kind: "signout1" | "resume1", user: TestUser, phone: Phone, signer: Phone = phone) {
  const { id, archive_id } = phone.device;
  return { device_id: id, archive_id, proof: await signer.sign([kind, user.userId, archive_id, id].join(".")) };
}

test("a signed-out phone leaves its owner's list, keeps the relationship key valid and comes back on sign-in", async () => {
  const { alice, bob, period } = await paired();
  const tablet = await installation(alice.account);
  const r = await request(alice, tablet, "personal");
  await alice.as.mutation(api.encryption.approve_device, await approval(r, alice.phone));
  await alice.as.mutation(api.encryption.enroll_device, await claim(r, tablet, alice.issuer));
  const before = await directory(alice);
  expect(before.account).not.toHaveProperty("signed_out");

  // Only the phone's own key can sign it out, and only for its owner.
  await denied(alice.as.mutation(api.encryption.sign_out_device, await presence("signout1", alice, alice.phone, tablet)));
  await denied(alice.as.mutation(api.encryption.sign_out_device, await presence("resume1", alice, alice.phone)));
  await denied(bob.as.mutation(api.encryption.sign_out_device, await presence("signout1", alice, alice.phone)));
  expect(await directory(alice)).toEqual(before);

  // The phone that proposed the current relationship key signs out.
  const signOut = await presence("signout1", alice, alice.phone);
  await alice.as.mutation(api.encryption.sign_out_device, signOut);
  await alice.as.mutation(api.encryption.sign_out_device, signOut);
  const after = await directory(alice);
  expect(after.account.signed_out).toEqual([alice.phone.device.id]);
  expect(after.account.devices).toEqual(before.account.devices);
  expect(after.epochs).toEqual(before.epochs);
  expect(after.epochs.at(-1)).toMatchObject({ sender_device_id: alice.phone.device.id, accepted_by: bob.phone.device.id });
  expect(after.epochs.at(-1)).not.toHaveProperty("ended_at");

  // The partner sees no change, and the other installation keeps sharing.
  const partner = await directory(bob);
  expect(partner.partner).not.toHaveProperty("signed_out");
  expect(partner.partner?.devices).toEqual(before.account.devices);
  const write = await note(alice, period, tablet);
  expect(await alice.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });

  // Signing in again with the kept keys puts the phone back on the list.
  await denied(alice.as.mutation(api.encryption.resume_device, await presence("resume1", alice, alice.phone, tablet)));
  await alice.as.mutation(api.encryption.resume_device, await presence("resume1", alice, alice.phone));
  expect(await directory(alice)).toEqual(before);
});
