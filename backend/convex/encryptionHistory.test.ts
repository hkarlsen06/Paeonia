import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { b64, wrappingKey } from "./encryption.testHelpers";
import {
  activate, approval, challenge, makePeriod, makeVault, paired, replacement, request, signedItem,
} from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { op } from "./media.testing";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-history-recovery-only");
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

/** Opens a couple's copy with one item's wrapping key, the way a phone does with a key from a grant. */
async function openWith(key: CryptoKey, envelope: string) {
  const parts = envelope.split(".");
  const header = parts.slice(0, 10).join(".");
  const decrypt = async (value: string, using: CryptoKey, role: string) => {
    const bytes = Uint8Array.from(atob(value), (c) => c.charCodeAt(0));
    return crypto.subtle.decrypt({
      name: "AES-GCM", iv: bytes.slice(0, 12), additionalData: new TextEncoder().encode(`${header}.${role}`),
    }, using, bytes.slice(12));
  };
  const content = await crypto.subtle.importKey("raw", await decrypt(parts[11]!, key, "shared"), "AES-GCM", false, ["decrypt"]);
  return new TextDecoder().decode(await decrypt(parts[12]!, content, "body"));
}

/** Bob approves Alice's new phone. Returns the keys the approval hands over and the new phone's proofs. */
async function approveNewPhone({ alice, bob, next, r, grant_id, page, period, coupleId }: Awaited<ReturnType<typeof example>>) {
  // Bob's phone grants one key per envelope the server lists. The keys, not the envelopes, go to Alice.
  const granted = new Map<string, CryptoKey>();
  let cursor: string | null = null;
  do {
    const listed: { envelopes: string[]; cursor: string | null } = await bob.as.query(
      api.encryptionHistory.released_page, { id: r.id, ...(cursor ? { cursor } : {}) },
    );
    for (const envelope of listed.envelopes) {
      const header = envelope.split(".").slice(0, 10).join(".");
      granted.set(header, await wrappingKey(period.sharedKey, header));
    }
    cursor = listed.cursor;
  } while (cursor);
  await bob.as.mutation(api.encryptionHistory.store_page, await page());
  await bob.as.mutation(api.encryption.approve_device, await approval(r, bob.phone, grant_id));
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, r));
  const renewed = await makePeriod(next, bob, coupleId, period);
  await activate(next, bob, renewed);

  const reader = async (route: string) => {
    const proof = ["read1", alice.userId, next.account.archive_id, next.phone.device.id, coupleId, renewed.epoch.id, route].join(".");
    return `${proof}.${await next.phone.sign(proof)}`;
  };
  return { granted, reader };
}

test("a phone its partner approved opens a letter written before the approval, and only once it arrives", async () => {
  const couple = await example();
  const { t, alice, bob, period } = couple;
  const id = newUuid();
  const arrives = new Date(Date.now() + 86_400_000).toISOString();
  const write = op();
  const revision = write.p_client_operation_id;
  const seal = (kind: string, object: string, value: string) => signedItem(bob, period, kind, object, revision, value, "g");
  await bob.as.mutation(api.letters.send_letter, {
    ...write, p_letter_id: id, p_delivery_kind: "at", p_deliver_at: arrives,
    p_template_key: await seal("letter_template", id, "miss_you".padEnd(16)),
    p_body: await seal("letter_body", id, "written before the new phone"),
    p_delivery_proof: await seal("letter_delivery", [id, "send", "at", Date.parse(arrives), "-"].join(":"), "1"),
  });

  const { granted, reader } = await approveNewPhone(couple);
  const inbox = async () => alice.as.query(api.letters.get_letters, { p_reader: await reader("letters:get_letters") });
  const open = async () => alice.as.mutation(api.letters.open_letter, { p_letter_id: id, p_reader: await reader("letters:open_letter") });
  expect(await inbox()).toMatchObject({ waiting: [], received: { letters: [] } });
  await expect(open()).rejects.toThrow(/42501/);

  vi.setSystemTime(new Date(arrives));
  await t.mutation(internal.letters.deliver_letter, { letter_id: id });
  expect((await inbox()).waiting).toMatchObject([{ id, state: "delivered", body: null, template_key: null }]);
  // The phone Alice replaced is still signed in, but it can't open the letter.
  await expect(alice.as.mutation(api.letters.open_letter, { p_letter_id: id })).rejects.toThrow(/42501/);
  const letter = await open();
  const key = granted.get(letter!.body!.split(".").slice(0, 10).join("."));
  expect(key, "the approval holds the letter's key").toBeDefined();
  expect(await openWith(key!, letter!.body!)).toBe("written before the new phone");
});

test("a phone its partner approved finds the envelopes kept for later, and opens one", async () => {
  const couple = await example();
  const { alice, bob, period } = couple;
  const id = newUuid();
  const write = op();
  const seal = (kind: string, object: string, value: string, audience: "s" | "g" = "g") =>
    signedItem(bob, period, kind, object, write.p_client_operation_id, value, audience);
  await bob.as.mutation(api.letters.send_letter, {
    ...write, p_letter_id: id, p_delivery_kind: "open_when", p_open_when: true,
    p_template_key: await seal("letter_template", id, "miss_you".padEnd(16)),
    p_body: await seal("letter_body", id, "written before the new phone"),
    p_occasion: await seal("letter_occasion", id, "key:cant_sleep".padEnd(256), "s"),
    p_delivery_proof: await seal("letter_delivery", [id, "send", "open_when", "-", "-"].join(":"), "1"),
  });
  const { granted, reader } = await approveNewPhone(couple);
  const header = (envelope: string) => envelope.split(".").slice(0, 10).join(".");
  const inbox = await alice.as.query(api.letters.get_letters, {
    p_reader: await reader("letters:get_letters"), p_open_when: true,
  });
  expect(inbox.for_later).toMatchObject([{ id, state: "sealed", body: null, template_key: null }]);
  // The couple's earlier shared key, which the approval hands over too, reads what stands on the envelope.
  const occasion = inbox.for_later![0]!.occasion!;
  expect(granted.has(header(occasion))).toBe(false);
  expect((await openWith(await wrappingKey(period.sharedKey, header(occasion)), occasion)).trimEnd()).toBe("key:cant_sleep");
  const letter = await alice.as.mutation(api.letters.open_letter, {
    p_letter_id: id, p_reader: await reader("letters:open_letter"), p_open_when: true,
  });
  const key = granted.get(header(letter!.body!));
  expect(key, "the approval holds the letter's key").toBeDefined();
  expect(await openWith(key!, letter!.body!)).toBe("written before the new phone");
});
