import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { b64 } from "./encryption.testHelpers";
import { approval, challenge, makeVault, paired, replacement, request, signedItem } from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { op } from "./media.testing";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-history-recovery-only");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function example(refresh = false) {
  const { t, alice, bob, period, coupleId } = await paired();
  const next = await makeVault(alice, alice.account);
  const r = refresh ? await request(alice, alice.phone, "history") : await request(alice, next.phone, "released");
  const grant_id = newUuid();
  async function page(index = 0) {
    const packet = b64(crypto.getRandomValues(new Uint8Array(128)).buffer);
    const device_id = bob.phone.device.id;
    const signature = await bob.phone.sign(
      ["history1", challenge(r), device_id, grant_id, index, await sha256Hex(packet)].join("."),
    );
    return { id: r.id, device_id, grant_id, page: index, packet, signature };
  }
  const read = (index = 0) => alice.as.query(api.encryptionHistory.read_page, { grant_id, page: index });
  return { t, alice, bob, next, r, grant_id, page, read, period, coupleId };
}

test("a new release requires approval from the current partner and leaves both existing identities intact", async () => {
  const { t, alice, bob, next, r, grant_id, page, read, period, coupleId } = await example(true);
  await expect(request(alice, next.phone, "history")).rejects.toThrow(/42501/);
  await expect(request(alice, alice.phone, "personal")).rejects.toThrow(/42501/);
  const object = [coupleId, period.epoch.id, grant_id].join(":");
  const receipt = await signedItem(alice, period, "accepted_history", object, r.id, "new eligible items", "p");
  const accept = api.encryptionHistory.accept_history;
  await expect(alice.as.mutation(accept, { id: r.id, receipt })).rejects.toThrow(/42501/);
  const first = await page();
  await bob.as.mutation(api.encryptionHistory.store_page, first);
  await bob.as.mutation(api.encryption.approve_device, await approval(r, bob.phone, grant_id));
  await expect(bob.as.mutation(accept, { id: r.id, receipt })).rejects.toThrow(/42501/);
  await expect(alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, r))).rejects.toThrow(/42501/);
  await expect(alice.as.mutation(accept, {
    id: r.id, receipt: await signedItem(alice, period, "accepted_history", object, newUuid(), "other", "p"),
  })).rejects.toThrow(/42501/);
  expect(await read()).toEqual({ packet: first.packet });
  await alice.as.mutation(accept, { id: r.id, receipt });
  await expect(alice.as.mutation(accept, { id: r.id, receipt })).rejects.toThrow(/42501/);
  vi.advanceTimersByTime(15 * 60_000);
  await t.mutation(internal.retention.prune_expired_rows, {});
  expect(await read()).toEqual({ packet: first.packet });
  const directory = await alice.as.query(api.encryption.directory_state, {});
  expect(directory.account.devices).toHaveLength(1);
  expect(directory.account.accounts).toHaveLength(1);
  expect(directory.epochs).toMatchObject([{ id: period.epoch.id }]);
  expect(directory.account.history_update).toEqual(receipt);
  expect(JSON.stringify(await bob.as.query(api.encryption.directory_state, {}))).not.toContain(receipt);
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
  expect((await alice.as.query(api.encryption.directory_state, {})).account.history_update).toEqual(receipt);
  await bob.as.mutation(api.relationship.leave_relationship, op());
  expect(JSON.stringify(await alice.as.query(api.encryption.directory_state, {}))).not.toContain(receipt);
  await expect(read()).rejects.toThrow(/42501/);
});

test("only the current approver stages history and only its approved requester may retrieve it", async () => {
  const { alice, bob, next, r, grant_id, page, read } = await example();
  const args = { id: r.id };
  const store = api.encryptionHistory.store_page;
  await expect(alice.as.query(api.encryptionHistory.released_page, args)).rejects.toThrow(/42501/);
  expect(await bob.as.query(api.encryptionHistory.released_page, args)).toMatchObject({ envelopes: [] });
  const first = await page();
  await expect(alice.as.mutation(store, first)).rejects.toThrow(/42501/);
  await expect(bob.as.mutation(store, await page(1))).rejects.toThrow(/42501/);
  await expect(bob.as.mutation(store, { ...first, grant_id: newUuid() })).rejects.toThrow(/42501/);
  await expect(bob.as.mutation(store, { ...first, packet: (await page()).packet })).rejects.toThrow(/42501/);
  await bob.as.mutation(store, first);
  await bob.as.mutation(store, first);
  await expect(bob.as.mutation(store, await page())).rejects.toThrow(/42501/);
  await bob.as.mutation(store, await page(1));
  await expect(read()).rejects.toThrow(/42501/);
  const approved = await approval(r, bob.phone, grant_id);
  await expect(bob.as.mutation(api.encryption.approve_device, { ...approved, history_id: undefined })).rejects.toThrow(/42501/);
  await bob.as.mutation(api.encryption.approve_device, approved);
  await expect(bob.as.mutation(store, await page(2))).rejects.toThrow(/42501/);
  await expect(bob.as.query(api.encryptionHistory.released_page, args)).rejects.toThrow(/42501/);
  await expect(bob.as.query(api.encryptionHistory.read_page, { grant_id, page: 0 })).rejects.toThrow(/42501/);
  expect(await read()).toEqual({ packet: first.packet });
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, r));
  expect(await read()).toEqual({ packet: first.packet });
  vi.advanceTimersByTime(15 * 60_000);
  await alice.as.query(api.encryption.directory_state, {});
  expect(await read()).toEqual({ packet: first.packet });
  await bob.as.mutation(api.relationship.leave_relationship, op());
  await expect(read()).rejects.toThrow(/42501/);
});

test("claiming keeps exactly the targeted pages and the expiry job removes abandoned transfers", async () => {
  const one = await example();
  const two = await example();
  const first = await one.page();
  await one.bob.as.mutation(api.encryptionHistory.store_page, first);
  await two.bob.as.mutation(api.encryptionHistory.store_page, await two.page());
  await one.bob.as.mutation(api.encryption.approve_device, await approval(one.r, one.bob.phone, one.grant_id));
  await one.alice.as.mutation(api.encryption.replace_vault, await replacement(one.alice, one.next, one.r));
  vi.advanceTimersByTime(15 * 60_000);
  for (const { t } of [one, two]) await t.mutation(internal.retention.prune_expired_rows, {});
  expect(await one.read()).toEqual({ packet: first.packet });
  await expect(two.read()).rejects.toThrow(/42501/);
  expect(await two.t.run(ctx => ctx.db.query("encryption_history_pages").collect())).toHaveLength(0);
});
