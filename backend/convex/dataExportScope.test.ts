import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { failure, op, setMediaEnv } from "./media.testing";
import { createCouple, newTest, type TestConvex, type TestCouple } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-21T08:30:00.000Z"));
});

afterEach(() => {
  vi.useRealTimers();
});

const run = (t: TestConvex) => t.finishAllScheduledFunctions(() => vi.advanceTimersByTime(60_000));

async function closedOwner() {
  const { t, alice, bob, coupleId, epoch } = await encryptedPair();
  const request = { p_include_files: false, p_language: "nb", p_device_assembly: true };
  await t.mutation(internal.admin.operator_ban_user, { p_user_id: alice.userId, p_reason: "test", p_operator: "test" });
  const job = await alice.as.mutation(api.dataExport.request_data_export, request);
  const message = ["export-owner1", alice.userId, job.id, alice.archiveId, alice.deviceId].join(".");
  const args = {
    p_export_id: job.id, p_archive_id: alice.archiveId, p_device_id: alice.deviceId,
    p_signature: await alice.device.sign(message),
  };
  const read = (proof = args) => alice.as.query(api.dataExportStatus.get_export_keys, proof);
  return { t, alice, bob, coupleId, epoch, request, args, read, message };
}

describe("a closed account can still read its own export on its approved phone", () => {
  test("the signed copy contains the owner's public history and current encrypted backup only", async () => {
    const { t, alice, bob, coupleId, epoch, read } = await closedOwner();
    expect((await failure(alice.as.query(api.encryption.directory_state, {}))).code).toBe("42501");
    expect(await read()).toBeNull();
    await run(t);
    expect(await alice.as.query(api.dataExportStatus.get_data_export, {}))
      .toMatchObject({ status: "ready", owner_archive_id: alice.archiveId });
    const person = await read();
    expect(person).toEqual({
      user_id: alice.userId,
      accounts: [{
        user_id: alice.userId, archive_id: alice.archiveId, generation: 1, predecessor: "-",
        signing_key: alice.root.publicKey, agreement_key: expect.any(String), backup: "fixture", signature: "fixture",
      }],
      devices: [{
        user_id: alice.userId, archive_id: alice.archiveId, id: alice.deviceId, signing_key: alice.device.publicKey,
        agreement_key: expect.any(String), certificate: expect.any(String),
      }],
    });
    for (const value of [bob.userId, bob.deviceId, bob.archiveId, coupleId, epoch]) {
      expect(JSON.stringify(person)).not.toContain(value);
    }
  });

  test("a login, the partner and a revoked installation cannot fetch keys", async () => {
    const { t, alice, bob, read, args, message } = await closedOwner();
    await run(t);
    expect(await bob.as.query(api.dataExportStatus.get_export_keys, args)).toBeNull();
    expect(await read({ ...args, p_device_id: newUuid() })).toBeNull();
    expect(await read({ ...args, p_device_id: bob.deviceId })).toBeNull();
    expect(await read({ ...args, p_archive_id: bob.archiveId })).toBeNull();
    expect((await failure(read({ ...args, p_signature: await bob.device.sign(message) }))).code).toBe("42501");
    expect((await failure(read({ ...args, p_signature: await alice.device.sign("not-the-export") }))).code).toBe("42501");
    expect(await read()).not.toBeNull();
    await t.run(async (ctx) => {
      const device = await getByUuid(ctx, "encryption_devices", alice.deviceId);
      await ctx.db.patch(device!._id, { revoked_at: new Date().toISOString() });
    });
    expect(await read()).toBeNull();
    expect((await alice.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("ready");
  });

  test("the proof cannot authorize a replacement copy or an expired one", async () => {
    const { t, alice, request, read, args } = await closedOwner();
    await run(t);
    expect(await read()).not.toBeNull();
    const fresh = await alice.as.mutation(api.dataExport.request_data_export, request);
    await run(t);
    expect(await read()).toBeNull();
    expect((await failure(read({ ...args, p_export_id: fresh.id }))).code).toBe("42501");
    const message = ["export-owner1", alice.userId, fresh.id, alice.archiveId, alice.deviceId].join(".");
    const freshProof = { ...args, p_export_id: fresh.id, p_signature: await alice.device.sign(message) };
    expect(await read(freshProof)).not.toBeNull();
    vi.advanceTimersByTime(31 * 86_400_000);
    expect(await read(freshProof)).toBeNull();
  });

  test("unbanning withdraws the route, and the former relationship's cleanup deadline invalidates the copy", async () => {
    const { t, alice, read, coupleId } = await closedOwner();
    await run(t);
    expect(await read()).not.toBeNull();
    await t.mutation(internal.admin.operator_unban_user, { p_user_id: alice.userId, p_operator: "test" });
    expect(await read()).toBeNull();
    expect(await alice.as.query(api.dataExportStatus.get_data_export, {})).not.toHaveProperty("owner_archive_id");
    await t.mutation(internal.admin.operator_ban_user, { p_user_id: alice.userId, p_reason: "test", p_operator: "test" });
    expect(await read()).not.toBeNull();
    await t.run(async (ctx) => {
      const couple = await getByUuid(ctx, "couples", coupleId);
      expect(couple?.status).toBe("ended");
      await ctx.db.patch(couple!._id, { delete_after: new Date().toISOString() });
    });
    expect(await read()).toBeNull();
    const status = await alice.as.query(api.dataExportStatus.get_data_export, {});
    expect(status?.status).toBe("expired");
    expect(status).not.toHaveProperty("owner_archive_id");
  });
});

async function endRelationship(t: TestConvex, couple: TestCouple) {
  await t.run(async (ctx) => {
    const row = await getByUuid(ctx, "couples", couple.coupleId);
    await ctx.db.patch(row!._id, { status: "ended", ended_at: new Date().toISOString() });
  });
}

describe("a copy cannot outlive the authority it was built with", () => {
  test("separating invalidates even an already signed link and allows a fresh, scoped request", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const me = couple.first.as;
    const request = { p_include_files: false, p_language: "en" };
    const job = await me.mutation(api.dataExport.request_data_export, request);
    await run(t);
    const proof = "5a".repeat(32);
    const links = async () => await me.mutation(api.dataExport.create_data_export_download_links, {
      p_export_id: job.id, p_proof_hash: await sha256Hex(proof),
    });
    const [first] = await links();
    const url = new URL(first!.url);
    const path = url.pathname + url.search;
    const download = () => t.fetch(path, { headers: { "X-Paeonia-Export-Proof": proof } });
    expect((await download()).status).toBe(200);
    await endRelationship(t, couple);
    expect((await download()).status).toBe(404);
    expect((await failure(links())).code).toBe("42501");
    expect((await me.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("expired");
    const next = await me.mutation(api.dataExport.request_data_export, request);
    expect(next.id).not.toBe(job.id);
    await run(t);
    expect((await me.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("ready");
  });

  test("starting account deletion revokes previously issued links before background removal", async () => {
    const t = newTest();
    const { first } = await createCouple(t);
    const job = await first.as.mutation(api.dataExport.request_data_export, {
      p_include_files: false, p_language: "en", p_device_assembly: true,
    });
    await run(t);
    const proof = "de".repeat(32);
    const args = { p_export_id: job.id, p_proof_hash: await sha256Hex(proof) };
    const links = () => first.as.mutation(api.dataExport.create_data_export_download_links, args);
    const [part] = await links();
    const url = new URL(part!.url);
    const download = () => t.fetch(url.pathname + url.search, { headers: { "X-Paeonia-Export-Proof": proof } });
    expect((await download()).status).toBe(200);
    await t.mutation(internal.accountDeletion.begin_account_deletion, { clerk_user_id: first.subject });
    expect((await download()).status).toBe(404);
    expect((await failure(links())).code).toBe("42501");
  });

  test("if a partner leaves while work is queued, the building copy expires instead of changing scope", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "nb" });
    await endRelationship(t, couple);
    await run(t);
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("expired");
    const staged = await t.run(async (ctx) => [
      ...await ctx.db.query("data_export_parts").collect(),
      ...await ctx.db.query("data_export_chunks").collect(),
    ]);
    expect(staged).toHaveLength(0);
  });
});

describe("device assembly", () => {
  test("a leaked URL alone cannot fetch a part, and the credential never enters storage or the URL", async () => {
    const t = newTest();
    const { first, second } = await createCouple(t);
    const request = await first.as.mutation(api.dataExport.request_data_export, {
      p_include_files: false, p_language: "en", p_device_assembly: true,
    });
    await run(t);
    expect(request).toMatchObject({ user_id: first.userId, device_assembly: true });
    const proof = "01".repeat(32);
    const proofHash = await sha256Hex(proof);
    const args = { p_export_id: request.id, p_proof_hash: proofHash };
    expect((await failure(second.as.mutation(api.dataExport.create_data_export_download_links, args))).code).toBe("42501");
    expect((await failure(first.as.mutation(api.dataExport.create_data_export_download_links, { p_export_id: request.id }))).code).toBe("42501");
    const [link] = await first.as.mutation(api.dataExport.create_data_export_download_links, args);
    expect(link!.url).not.toContain(proof);
    expect(link!.url).not.toContain(proofHash);
    const url = new URL(link!.url);
    const path = url.pathname + url.search;
    expect((await t.fetch(path)).status).toBe(403);
    expect((await t.fetch(path, { headers: { "X-Paeonia-Export-Proof": "02".repeat(32) } })).status).toBe(403);
    const response = await t.fetch(path, { headers: { "X-Paeonia-Export-Proof": proof } });
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
    const bytes = new Uint8Array(await response.arrayBuffer());
    expect(bytes.length).toBe(link!.byte_size);
    expect(await sha256Hex(bytes)).toBe(link!.sha256);
    const size = new DataView(bytes.buffer).getUint32(0);
    const index = JSON.parse(new TextDecoder().decode(bytes.slice(4, size + 4)));
    expect(index).toMatchObject({
      version: 3, export_id: request.id, user_id: first.userId,
      scope_hash: link!.scope_hash, part_number: 1, part_count: 1,
    });
    const rows = await t.run(async (ctx) => [
      ...await ctx.db.query("data_exports").collect(),
      ...await ctx.db.query("data_export_parts").collect(),
    ]);
    expect(JSON.stringify(rows)).not.toContain(proof);
    expect(JSON.stringify(rows)).not.toContain(proofHash);
    expect(index.entries.slice(0, 2).map((entry: { path: string }) => entry.path)).toEqual(["README.md", "manifest.json"]);
    expect(index.entries.reduce((n: number, x: { bytes: number }) => n + x.bytes, size + 4)).toBe(bytes.length);
  });
});

test("an enrolled account always gets a protected transport, its own note only, and no future access after rotation", async () => {
  const { t, alice, bob, epoch } = await encryptedPair();
  const canary = "export-note-" + newUuid();
  const notes = await Promise.all([alice, bob].map(async (writer) => {
    const args = op();
    const note = await writer.seal("note", writer.userId, args.p_client_operation_id, canary + writer.userId);
    await writer.as.mutation(api.stories.set_note, { ...args, p_text: note });
    return note;
  }));
  // Omitting the assembly flag still gives a protected transport.
  const request = await alice.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "nb" });
  expect(request.device_assembly).toBe(true);
  await run(t);
  const proof = "ab".repeat(32);
  const args = { p_export_id: request.id, p_proof_hash: await sha256Hex(proof) };
  const [link] = await alice.as.mutation(api.dataExport.create_data_export_download_links, args);
  const url = new URL(link!.url);
  const download = () => t.fetch(url.pathname + url.search, { headers: { "X-Paeonia-Export-Proof": proof } });
  const response = await download();
  const bytes = new Uint8Array(await response.arrayBuffer());
  const length = new DataView(bytes.buffer).getUint32(0);
  const index = JSON.parse(new TextDecoder().decode(bytes.slice(4, length + 4)));
  let offset = length + 4;
  let decoded = "";
  for (const entry of index.entries) {
    const blob = new Blob([bytes.slice(offset, offset + entry.bytes)]);
    offset += entry.bytes;
    decoded += entry.kind === "rows"
      ? await new Response(blob.stream().pipeThrough(new DecompressionStream("deflate-raw"))).text()
      : await blob.text();
  }
  expect(decoded).toContain(notes[0]);
  expect(decoded).not.toContain(notes[1]);
  expect(decoded).not.toContain(canary);
  expect(decoded).not.toContain("agreement_key");
  expect(decoded).not.toContain("signing_key");
  expect(decoded).not.toContain("encrypted_descriptor");
  expect(decoded).toContain("privat nøkkel");
  expect(offset).toBe(bytes.length);
  await t.run(async (ctx) => {
    const key = await getByUuid(ctx, "encryption_epochs", epoch);
    await ctx.db.patch(key!._id, { ended_at: new Date().toISOString() });
  });
  expect((await download()).status).toBe(404);
  expect((await failure(alice.as.mutation(api.dataExport.create_data_export_download_links, args))).code).toBe("42501");
});

test("account recovery cannot reuse an export authorized under a different archive", async () => {
  const { t, alice } = await encryptedPair();
  const request = await alice.as.mutation(api.dataExport.request_data_export, {
    p_include_files: false, p_language: "en", p_device_assembly: true,
  });
  await run(t);
  const proof = "37".repeat(32);
  const args = { p_export_id: request.id, p_proof_hash: await sha256Hex(proof) };
  const links = () => alice.as.mutation(api.dataExport.create_data_export_download_links, args);
  const [part] = await links();
  const url = new URL(part!.url);
  const download = () => t.fetch(url.pathname + url.search, { headers: { "X-Paeonia-Export-Proof": proof } });
  expect((await download()).status).toBe(200);
  await t.run(async (ctx) => {
    const account = await ctx.db.query("encryption_accounts")
      .withIndex("by_user_current", q => q.eq("user_id", alice.userId).eq("superseded_at", undefined)).unique();
    await ctx.db.patch(account!._id, { archive_id: newUuid(), generation: account!.generation + 1 });
  });
  expect((await download()).status).toBe(404);
  expect((await failure(links())).code).toBe("42501");
  expect((await alice.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("expired");
});
