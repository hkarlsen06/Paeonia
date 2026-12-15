import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { creation, makeVault } from "./encryptionTrust.testing";
import { toClientOperation } from "./lib/clientOperationArgs";
import { isSupersededClientOperation, runClientOperation } from "./lib/clientOperations";
import { exportAuthority } from "./lib/dataExportScope";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { retireOperationPage } from "./lib/legacyRetirement";
import { isPriorGrant } from "./lib/locationConsent";
import { locationPreference } from "./lib/locationPause";
import { findProfile } from "./lib/profiles";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { addMs, nowIso } from "./lib/time";
import { op } from "./media.testing";
import { createCouple, createSignedInUser, grantLifetime, newTest, type TestConvex, type TestUser } from "./test.setup";

const now = "2027-01-08T10:00:00.000Z";
beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(now));
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.useRealTimers();
});

async function enroll(user: TestUser) {
  await user.as.mutation(api.encryption.create_vault, await creation(await makeVault(user)));
}

function operation(marker: string) {
  return toClientOperation(op(), { kind: "write_note", scope: "notes", request: { marker } });
}

const receipt = (user: TestUser, id: string) => user.as.run(ctx => ctx.db.query("client_operations")
  .withIndex("by_user_id_client_operation_id", q => q.eq("user_id", user.userId).eq("client_operation_id", id))
  .unique());

describe("enrollment retirement", () => {
  test("the replay boundary is atomic, including older pages and protected writes at the same timestamp", async () => {
    const t = newTest({ enforceLimits: true });
    const user = await createSignedInUser(t);
    const first = operation("old private request");
    const write = (input: typeof first, work: () => Promise<string>) =>
      user.as.run(ctx => runClientOperation(ctx, user.userId, input, work));
    const never = async () => { throw new Error("the write ran twice"); };
    await write(first, async () => "old private response");
    const original = (await receipt(user, first.client_operation_id))!;
    await t.run(async ctx => {
      const { _id, _creationTime, ...copy } = original;
      for (let i = 1; i <= 70; ++i) {
        await ctx.db.insert("client_operations", {
          ...copy, id: newUuid(), client_operation_id: newUuid(), client_sequence: first.client_sequence + i,
        });
      }
    });
    await enroll(user);
    // The first page cannot have scrubbed the oldest receipt yet.
    expect((await receipt(user, first.client_operation_id))?.stored_response).toBe("old private response");
    await expect(write(first, never)).rejects.toThrow(/23505/);
    const fresh = operation("protected request");
    await write(fresh, async () => "protected response");
    // convex-test advances its clock when a continuation is scheduled.
    // Tie the indexed timestamps explicitly to exercise that boundary.
    const freshId = (await receipt(user, fresh.client_operation_id))!._id;
    await t.run(ctx => ctx.db.patch(freshId, { created_at: original.created_at }));
    const saved = (await receipt(user, fresh.client_operation_id))!;
    expect(saved.created_at).toBe(original.created_at);
    // Revisit the first page as well to prove the marker protects newer receipts.
    await t.run(ctx => retireOperationPage(ctx, user.userId, null));
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const rows = await t.run(ctx => ctx.db.query("client_operations").collect());
    const retired = rows.filter(row => row.client_operation_id !== fresh.client_operation_id);
    expect(retired).toHaveLength(71);
    for (const row of retired) {
      expect(row.request_hash).toBe("retired");
      expect(row.response_hash).toBeUndefined();
      expect(row.stored_response).toBeUndefined();
      expect(row.status).toBe("succeeded");
    }
    expect(await receipt(user, fresh.client_operation_id)).toEqual(saved);
    await expect(write(fresh, never)).resolves.toBe("protected response");
    await expect(write({ ...fresh, request: first.request }, never)).rejects.toThrow(/23505/);
    await expect(write(first, never)).rejects.toThrow(/23505/);
    // The protected write's sequence is lower than the tombstones checked here.
    expect(await t.run(ctx => isSupersededClientOperation(ctx, user.userId, {
      ...first, client_sequence: first.client_sequence + 65,
    }))).toBe(true);
  });

  test("a sealed note can race a retirement pass and replay after its receipt is revisited", async () => {
    const { alice, t } = await encryptedPair();
    const args = op();
    const text = await alice.seal("note", alice.userId, args.p_client_operation_id, "protected content");
    const save = () => alice.as.mutation(api.stories.set_note, { ...args, p_text: text });
    const retire = () => t.run(ctx => retireOperationPage(ctx, alice.userId, null));
    const [result] = await Promise.all([save(), retire()]);
    const original = await receipt(alice, args.p_client_operation_id);
    expect(original).not.toBeNull();
    await retire();
    await expect(save()).resolves.toEqual(result);
    expect(await receipt(alice, args.p_client_operation_id)).toEqual(original);
    expect(await t.run(ctx => ctx.db.query("couple_notes").collect())).toMatchObject([{ text }]);
  });

  test("an active partner cannot replay legacy content or reopen it by leaving, and unrelated legacy pairs keep working", async () => {
    const t = newTest();
    const pair = await createCouple(t);
    const other = await createCouple(t);
    const input = operation("shared");
    const write = (user: TestUser) =>
      user.as.run(ctx => runClientOperation(ctx, user.userId, input, async () => "shared response"));
    for (const user of [pair.first, pair.second, other.first]) await write(user);
    const peerBefore = await receipt(pair.second, input.client_operation_id);
    const otherBefore = await receipt(other.first, input.client_operation_id);
    await enroll(pair.first);
    await expect(write(pair.first)).rejects.toThrow(/23505/);
    await expect(write(pair.second)).rejects.toThrow(/23505/);
    expect(await receipt(pair.second, input.client_operation_id)).toEqual(peerBefore);
    await t.run(ctx => endRelationshipForPair(ctx, pair.pairId, pair.first.userId, "user_left"));
    await expect(write(pair.second)).rejects.toThrow(/23505/);
    await expect(write(other.first)).resolves.toBe("shared response");
    expect(await receipt(other.first, input.client_operation_id)).toEqual(otherBefore);
    vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", "");
    await expect(write(other.first)).rejects.toThrow(/23505/);
  });

  test("a lost join or leave response retries under the policy established by that write", async () => {
    vi.stubEnv("INVITE_CODE_PEPPER", "test-value-for-synthetic-pairing-only");
    const t = newTest();
    const first = await createSignedInUser(t);
    const second = await createSignedInUser(t);
    await grantLifetime(t, first.userId);
    await enroll(first);
    const { invite_code } = await first.as.mutation(api.pairing.create_pairing_invite, op());
    const join = { ...op(), p_invite_code: invite_code };
    const joined = await second.as.mutation(api.pairing.accept_pairing_invite, join);
    expect(joined.couple_id).toBeTruthy();
    await expect(second.as.mutation(api.pairing.accept_pairing_invite, join)).resolves.toEqual(joined);
    const leave = op();
    await expect(second.as.mutation(api.relationship.leave_relationship, leave)).resolves.toBe(true);
    await expect(second.as.mutation(api.relationship.leave_relationship, leave)).resolves.toBe(true);
  });

  test("deliberately disclosed support reports still replay and authored history stays available to its importer", async () => {
    const t = newTest();
    const { first, coupleId } = await createCouple(t);
    const note = await t.run(ctx => ctx.db.insert("couple_notes", {
      user_id: first.userId, couple_id: coupleId, created_at: now, text: "authored history",
    }));
    const args = {
      ...op(), p_report_id: newUuid(), p_message: "sent to support", p_screenshot_asset_ids: [],
      p_diagnostics: {
        app_version: "1", app_build: "1", os_version: "27", device_model: "test", app_language: "en",
        locale: "en_US", time_zone: "UTC", text_size: "large", appearance: "light" as const,
        voice_over: false, reduce_motion: false, low_power_mode: false, notifications: "allowed",
      },
    };
    const send = () => first.as.mutation(api.problemReports.send_problem_report, args);
    const report = await send();
    const before = await receipt(first, args.p_client_operation_id);
    await enroll(first);
    await expect(send()).resolves.toEqual(report);
    expect(await receipt(first, args.p_client_operation_id)).toEqual(before);
    expect(await t.run(async ctx => (await ctx.db.get(note))?.text)).toBe("authored history");
    expect(await t.run(async ctx => (await getByUuid(ctx, "problem_reports", report.id))?.message)).toBe("sent to support");
    expect(await t.run(async ctx => (await findProfile(ctx, first.userId))?.display_name)).toBe("First Partner");
  });

  test("old positions, weather, batteries, busy times, paused consent and implicit opt-ins do not carry over", async () => {
    const t = newTest({ enforceLimits: true });
    const pair = await createCouple(t);
    const untouched = await createCouple(t);
    for (const { coupleId, first, second } of [pair, untouched]) {
      await seedStatus(t, coupleId, first.userId);
      await seedStatus(t, coupleId, second.userId);
    }
    await enroll(pair.first);
    for (const user of [pair.first, pair.second]) {
      const choice = (await t.run(ctx => locationPreference(ctx, pair.coupleId, user.userId)))!;
      expect(choice.is_enabled).toBe(false);
      expect(choice.updates_while_closed).toBe(false);
      expect(choice.rejected_through).toBe(addMs(now, 45_000));
      for (const key of ["consent_version", "paused_until", "enabled_at", "location_permission", "device_state_reported_at"]) {
        expect(choice).not.toHaveProperty(key);
      }
      expect(choice.choice_at).toBeTruthy();
      expect(isPriorGrant(choice, choice.choice_at, addMs(now, -1), now)).toBe(true);
      expect(isPriorGrant(choice, undefined, now, now)).toBe(true);
      const profile = (await t.run(ctx => findProfile(ctx, user.userId)))!;
      expect(profile.shares_battery).toBe(false);
      expect(profile.battery_choice_at).toBeTruthy();
      expect(profile.talk_status).toBeUndefined();
      await expect(user.as.query(api.location.get_own_location_sharing, {})).resolves.toMatchObject({
        couple_id: pair.coupleId, is_enabled: false, choice_at: choice.choice_at,
      });
      await expect(user.as.mutation(api.memberStatus.set_shares_battery, { p_shares: true })).rejects.toThrow(/42501/);
      await expect(user.as.mutation(api.location.update_location_sharing_preference, {
        ...op(), p_couple_id: pair.coupleId, p_is_enabled: true, p_consent_version: "legacy",
      })).rejects.toThrow(/42501/);
    }
    for (const table of ["latest_partner_locations", "member_status"] as const) {
      const rows = await t.run(ctx => ctx.db.query(table).collect());
      expect(rows.map(row => row.couple_id)).toEqual([untouched.coupleId, untouched.coupleId]);
    }
    expect(await t.run(ctx => locationPreference(ctx, untouched.coupleId, untouched.first.userId)))
      .toMatchObject({ is_enabled: true, updates_while_closed: true, consent_version: "legacy" });
    expect((await t.run(ctx => findProfile(ctx, untouched.first.userId)))?.talk_status?.busy).toBe(true);
  });

  test("there is a cutoff even when the first location choice was queued offline", async () => {
    const t = newTest();
    const { first, second, coupleId } = await createCouple(t);
    await enroll(first);
    const choice = (await t.run(ctx => locationPreference(ctx, coupleId, first.userId)))!;
    expect(choice.is_enabled).toBe(false);
    expect(isPriorGrant(choice, choice.choice_at, addMs(now, -1), now)).toBe(true);
    expect((await t.run(ctx => findProfile(ctx, first.userId)))?.shares_battery).toBe(false);
    // A legacy deployment may retain an earlier policy timestamp after a
    // different pairing. It cannot prove a positive choice under these keys.
    await t.run(async ctx => {
      const peerChoice = (await locationPreference(ctx, coupleId, second.userId))!;
      await ctx.db.patch(peerChoice._id, { is_enabled: true, consent_version: "legacy" });
      const profile = (await findProfile(ctx, second.userId))!;
      await ctx.db.patch(profile._id, { shares_battery: true });
    });
    await enroll(second);
    expect(await t.run(ctx => locationPreference(ctx, coupleId, first.userId))).toEqual(choice);
    expect((await t.run(ctx => locationPreference(ctx, coupleId, second.userId)))?.is_enabled).toBe(false);
    expect((await t.run(ctx => findProfile(ctx, second.userId)))?.shares_battery).toBe(false);
  });

  test("ready and building exports close at enrollment, discard late files and clean large staged sets", async () => {
    const t = newTest({ enforceLimits: true });
    const { first, second } = await createCouple(t);
    const other = await createSignedInUser(t);
    const ready = await seedExport(t, first, "ready");
    const preparing = await seedExport(t, first, "preparing", 37);
    const peer = await seedExport(t, second, "ready");
    const unrelated = await seedExport(t, other, "ready");
    const serve = (part_id: string) => t.query(internal.dataExport.get_part_for_serve, { part_id });
    expect(await serve(ready.partId)).not.toBeNull();
    expect(await serve(peer.partId)).not.toBeNull();
    await enroll(first);
    for (const item of [ready, preparing, peer]) {
      expect(await serve(item.partId)).toBeNull();
      expect((await t.run(ctx => getByUuid(ctx, "data_exports", item.id)))?.status).toBe("expired");
      expect(await t.mutation(internal.dataExport.get_export_job, { export_id: item.id })).toBeNull();
      expect(await t.mutation(internal.dataExport.finish_export, { export_id: item.id })).toBe(false);
    }
    await expect(first.as.mutation(api.dataExport.create_data_export_download_links, {
      p_export_id: ready.id,
    })).rejects.toThrow(/42501/);
    const late = await t.run(ctx => ctx.storage.store(new Blob(["late part"])));
    const chunk = await t.run(ctx => ctx.storage.store(new Blob(["late chunk"])));
    expect(await t.mutation(internal.dataExport.record_export_part, {
      export_id: preparing.id, part_number: 1, storage_id: late, byte_size: 9,
    })).toBe(false);
    expect(await t.mutation(internal.dataExport.record_export_chunk, {
      ...chunkMetadata, export_id: preparing.id, storage_id: chunk, chunk_index: 38,
    })).toBe(false);
    const fresh = await seedExport(t, first, "ready");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const old = [late, chunk, ...ready.files, ...preparing.files, ...peer.files];
    expect(await t.run(async ctx => (await Promise.all(old.map(id => ctx.db.system.get(id)))).every(row => !row))).toBe(true);
    expect(await t.run(ctx => ctx.db.query("data_export_chunks").collect())).toHaveLength(0);
    expect(await t.run(ctx => ctx.db.query("data_export_parts").collect())).toHaveLength(2);
    expect(await serve(fresh.partId)).toMatchObject({ sealed: true });
    expect(await serve(unrelated.partId)).toMatchObject({ sealed: false });
  });
});

async function seedStatus(t: TestConvex, couple_id: string, user_id: string) {
  await t.run(async ctx => {
    const profile = (await findProfile(ctx, user_id))!;
    await ctx.db.patch(profile._id, {
      talk_status: { busy: true, source: "focus", set_at: now }, shares_battery: true,
    });
    await ctx.db.insert("location_sharing_preferences", {
      user_id, couple_id, is_enabled: true, updates_while_closed: true, consent_version: "legacy",
      enabled_at: now, paused_until: addMs(now, 3_600_000), location_permission: "always",
      device_state_reported_at: now, created_at: now, updated_at: now, source: "settings_toggle",
    });
    await ctx.db.insert("latest_partner_locations", {
      user_id, couple_id, latitude: 10, longitude: 12, accuracy_m: 5, source: "manual_refresh",
      captured_at: addMs(now, 45_000), received_at: now, updated_at: now,
      client_id: newUuid(), client_operation_id: newUuid(), client_sequence: 1,
    });
    await ctx.db.insert("member_status", {
      user_id, couple_id, updated_at: now,
      battery: { level: 42, charging: false, reported_at: now, device: "phone" },
      weather: { temperature_c: 12, condition: "clear", symbol: "sun", is_daylight: true, reported_at: now },
    });
  });
}

const chunkMetadata = { source_table: "couple_notes", group: "notes", row_count: 1, size: 10, crc: 42, byte_size: 10 };

async function seedExport(t: TestConvex, user: TestUser, status: "ready" | "preparing", count = 0) {
  return t.run(async ctx => {
    const { hash, encrypted } = await exportAuthority(ctx, user.userId);
    const id = newUuid();
    const partId = newUuid();
    const part = new Blob(["synthetic archive"]);
    const storage = await ctx.storage.store(part);
    const files = [storage];
    await ctx.db.insert("data_exports", {
      id, user_id: user.userId, status, scope_hash: hash, device_assembly: encrypted,
      include_files: true, progress: 1, row_count: 1, file_count: 1, skipped_file_count: 0, part_count: 1,
      byte_size: part.size, locale: "en", expires_at: addMs(now, 86_400_000), created_at: now, updated_at: now,
    });
    await ctx.db.insert("data_export_parts", {
      id: partId, export_id: id, part_number: 1, storage_id: storage, byte_size: part.size,
      file_name: "test.zip", asset_ids: [], created_at: now,
    });
    for (let i = 0; i < count; ++i) {
      const chunk = await ctx.storage.store(new Blob(["synthetic " + i]));
      files.push(chunk);
      await ctx.db.insert("data_export_chunks", {
        ...chunkMetadata, id: newUuid(), export_id: id, storage_id: chunk, chunk_index: i, created_at: now,
      });
    }
    return { id, partId, files };
  });
}
