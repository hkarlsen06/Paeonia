import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { newUuid } from "./lib/ids";
import { queueMemoryMediaAssetsIfOrphaned } from "./lib/mediaOrphans";
import { tombstoneReportTargets } from "./lib/reports";
import { enqueueReportSnapshotAssets } from "./lib/reportTargets";
import { makeAsset, makeChatMessage, makeDailyAnswer, makeMemory, operation } from "./reports.fixtures";
import { createCouple, newTest, transactionIso, type TestConvex, type TestCouple } from "./test.setup";

const START = new Date("2026-10-10T12:00:00.000Z");

// Snapshot copies run on backgroundWorkpool, whose loop waits on timers. Fake
// them all, so finishAllScheduledFunctions can move the clock.
beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(START);
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

/**
 * Files a report. The server no longer copies files by itself when a report is filed, because
 * every file of a hosted account is sealed. The copy worker is still in the source, so these tests
 * queue its jobs by hand, as the report did for a plain file.
 */
async function report(t: TestConvex, couple: TestCouple, kind: string, targetId: string, extra: Record<string, unknown> = {}) {
  const reportId = await couple.second.as.mutation(api.reports.submit_leave_and_report, {
    p_reason: "privacy",
    p_note: null,
    p_target_kind: kind,
    p_target_id: targetId,
    p_target_aux_id: null,
    p_block_reported_user: false,
    ...operation(),
    ...extra,
  });
  await t.run(async (ctx) => {
    const row = await ctx.db.query("content_reports").filter((q) => q.eq(q.field("id"), reportId)).unique();
    const snapshot = await ctx.db.query("report_snapshots").withIndex("by_report_id", (q) => q.eq("report_id", reportId)).unique();
    if (!row || !snapshot) return;
    const target = (snapshot.snapshot as { target?: Record<string, unknown> }).target ?? {};
    await enqueueReportSnapshotAssets(ctx, reportId, row.reported_user_id, target);
  });
  return reportId;
}

const act = (t: TestConvex, reportId: string, action: string, extra: Record<string, unknown> = {}) =>
  t.mutation(internal.moderation.apply_report_moderation_action, {
    p_report_id: reportId,
    p_action_kind: action,
    p_operator_identifier: "ops@paeonia.no",
    ...extra,
  });

async function memorySetup() {
  const t = newTest();
  const couple = await createCouple(t);
  const asset = await makeAsset(t, couple);
  const memory = await makeMemory(t, couple, [asset.id]);
  const reportId = await report(t, couple, "memory", memory.id);
  // Finish the snapshot copy before applying moderation, keeping the worker clock monotonic.
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  const memoryRow = () =>
    t.run((ctx) => ctx.db.query("memories").withIndex("by_uuid", (q) => q.eq("id", memory.id)).unique());
  const assetRow = () =>
    t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", asset.id)).unique());
  return { t, couple, asset, memory, reportId, memoryRow, assetRow };
}

/** Puts the snapshot asset back to the state it has right after the report, before any copy. */
async function resetCopy(t: TestConvex) {
  await t.run(async (ctx) => {
    for (const row of await ctx.db.query("report_snapshot_assets").collect()) {
      await ctx.db.patch(row._id, {
        copy_status: "pending_copy",
        copy_completed_at: undefined,
        storage_id: undefined,
      });
    }
  });
}

describe("apply_report_moderation_action", () => {
  test("hide and restore change the memory and close the report", async () => {
    const { t, reportId, memory, memoryRow } = await memorySetup();
    const resolvedAt = await transactionIso(t);
    const actionId = await act(t, reportId, "hide", { p_reason: "privacy", p_notes: "checked" });

    const hidden = (await memoryRow())!;
    expect(hidden).toMatchObject({ moderation_status: "hidden", moderation_report_id: reportId, revision: 2 });
    const actions = await t.run((ctx) => ctx.db.query("moderation_actions").collect());
    expect(actions).toHaveLength(1);
    expect(actions[0]).toMatchObject({
      id: actionId,
      report_id: reportId,
      action_kind: "hide",
      status: "applied",
      target_kind: "memory",
      target_id: memory.id,
      previous_moderation_status: "visible",
      new_moderation_status: "hidden",
      storage_action: "none",
      operator_kind: "operator",
      operator_identifier: "ops@paeonia.no",
      reason: "privacy",
      notes: "checked",
    });
    const state = await t.run(async (ctx) => ({
      report: (await ctx.db.query("content_reports").collect())[0],
      snapshot: (await ctx.db.query("report_snapshots").collect())[0],
      assets: await ctx.db.query("report_snapshot_assets").collect(),
    }));
    expect(state.report).toMatchObject({ status: "action_taken", resolved_at: resolvedAt });
    expect(Date.parse(state.snapshot.delete_after!) - Date.parse(resolvedAt)).toBe(180 * 86_400_000);
    expect(state.assets[0].delete_after).toBe(state.snapshot.delete_after);

    vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
    await act(t, reportId, "restore");
    const visible = (await memoryRow())!;
    expect(visible).toMatchObject({ moderation_status: "visible", revision: 3 });
    expect(visible.moderation_report_id).toBeUndefined();
    const restored = await t.run(async (ctx) => ({
      report: (await ctx.db.query("content_reports").collect())[0],
      snapshot: (await ctx.db.query("report_snapshots").collect())[0],
    }));
    expect(restored.report).toMatchObject({ status: "closed", resolved_at: resolvedAt });
    // The retention clock starts once.
    expect(restored.snapshot.delete_after).toBe(state.snapshot.delete_after);
  });

  test("remove queues the media for storage deletion and blocks a restore", async () => {
    const { t, reportId, assetRow, memoryRow } = await memorySetup();
    await act(t, reportId, "remove");
    expect(await memoryRow()).toMatchObject({ moderation_status: "removed" });
    expect(await assetRow()).toMatchObject({
      deleted_at: await transactionIso(t),
      storage_delete_status: "pending",
    });
    const [action] = await t.run((ctx) => ctx.db.query("moderation_actions").collect());
    expect(action.storage_action).toBe("queued_delete");
    await expect(act(t, reportId, "restore")).rejects.toThrow(
      /23514.*cannot restore content with media queued for storage deletion/,
    );
  });

  test("restore is refused for content moderated by a different report", async () => {
    const { t, couple, reportId, memory } = await memorySetup();
    // A repeat of an open report returns it, so the second report comes after the first is closed.
    await act(t, reportId, "dismiss");
    const other = await report(t, couple, "memory", memory.id);
    expect(other).not.toBe(reportId);
    await act(t, other, "hide");
    await expect(act(t, reportId, "restore")).rejects.toThrow(
      /23514.*cannot restore content moderated by a different report/,
    );
  });

  test("delete_storage needs assets, and reject_upload marks a reported media asset", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const memory = await makeMemory(t, couple);
    const bare = await report(t, couple, "memory", memory.id);
    await expect(act(t, bare, "delete_storage")).rejects.toThrow(
      /23514.*delete_storage found no storage assets for this target/,
    );

    const asset = await makeAsset(t, couple);
    const mediaReport = await report(t, couple, "media_asset", asset.id);
    await act(t, mediaReport, "reject_upload");
    const row = await t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", asset.id)).unique());
    expect(row).toMatchObject({ moderation_status: "rejected", moderation_report_id: mediaReport });
    await act(t, mediaReport, "delete_storage");
    const deleted = await t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", asset.id)).unique());
    expect(deleted).toMatchObject({ moderation_status: "removed", storage_delete_status: "pending" });
  });

  test("validates the operator input and the target", async () => {
    const { t, couple, reportId } = await memorySetup();
    await expect(act(t, newUuid(), "hide")).rejects.toThrow(/22023.*content report was not found/);
    await expect(act(t, reportId, "explode")).rejects.toThrow(/23514.*moderation action is not supported/);
    await expect(act(t, reportId, "hide", { p_operator_identifier: "   " })).rejects.toThrow(
      /moderation operator identifier is required/,
    );
    const conduct = await report(t, couple, "conduct", couple.first.userId);
    await expect(act(t, conduct, "hide")).rejects.toThrow(/23514.*moderation action cannot change this target kind/);
    // Pair level actions do not need a target to change.
    await act(t, conduct, "create_pair_warning");
  });

  test("a deleted target cannot be moderated", async () => {
    const { t, reportId, memory, memoryRow } = await memorySetup();
    const row = (await memoryRow())!;
    await t.run(async (ctx) => {
      await tombstoneReportTargets(ctx, "memory", memory.id);
      await ctx.db.delete(row._id);
    });
    await expect(act(t, reportId, "hide")).rejects.toThrow(/22023.*moderation target was not found/);
    const [target] = await t.run((ctx) => ctx.db.query("content_report_targets").collect());
    expect(target.live_target_deleted_at).toBeDefined();
  });

  test("pair warnings and blocks", async () => {
    const { t, couple, reportId } = await memorySetup();
    // The report already raised a warning. Creating it again changes nothing.
    await act(t, reportId, "create_pair_warning");
    expect(await t.run((ctx) => ctx.db.query("pair_safety_warning_flags").collect())).toHaveLength(1);
    await act(t, reportId, "clear_pair_warning");
    expect(await t.run((ctx) => ctx.db.query("pair_safety_warning_flags").collect())).toHaveLength(0);

    // Submitting the report ended the relationship. Reopen it so the block has one to end.
    await t.run(async (ctx) => {
      for (const couple of await ctx.db.query("couples").collect()) await ctx.db.patch(couple._id, { status: "active" });
      for (const member of await ctx.db.query("couple_members").collect()) await ctx.db.patch(member._id, { status: "active" });
      for (const event of await ctx.db.query("relationship_sync_events").collect()) await ctx.db.delete(event._id);
    });
    await act(t, reportId, "block_pair");
    const blocks = await t.run((ctx) => ctx.db.query("relationship_blocks").collect());
    expect(blocks[0]).toMatchObject({
      blocked_by_user_id: couple.second.userId,
      blocked_user_id: couple.first.userId,
      source_report_id: reportId,
    });
    const events = await t.run((ctx) => ctx.db.query("relationship_sync_events").collect());
    const reasonFor = (userId: string) => events.find((event) => event.user_id === userId)?.reason;
    expect(reasonFor(couple.second.userId)).toBe("moderation_block");
    // The reported partner reads an ordinary leave.
    expect(reasonFor(couple.first.userId)).toBe("user_left");

    // An unblock deletes the block. The moderation action is the record of it.
    await act(t, reportId, "unblock_pair");
    expect(await t.run((ctx) => ctx.db.query("relationship_blocks").collect())).toEqual([]);
    const actions = await t.run((ctx) => ctx.db.query("moderation_actions").collect());
    expect(actions.map((action) => action.action_kind)).toContain("unblock_pair");
  });

  test("infer_report_target_for_moderation resolves the target ids", async () => {
    const { t, reportId, memory } = await memorySetup();
    const rows = await t.query(internal.moderation.infer_report_target_for_moderation, { p_report_id: reportId });
    expect(rows).toEqual([{ target_kind: "memory", target_id: memory.id, target_aux_id: null }]);
    expect(await t.query(internal.moderation.infer_report_target_for_moderation, { p_report_id: newUuid() })).toEqual([]);
  });
});

describe("report snapshot assets", () => {
  async function snapshotAssetRow(t: TestConvex) {
    return (await t.run((ctx) => ctx.db.query("report_snapshot_assets").collect()))[0];
  }

  /** A reported memory with one photo, before the pool has copied it. */
  async function queuedCopy() {
    const t = newTest();
    const couple = await createCouple(t);
    const asset = await makeAsset(t, couple);
    const memory = await makeMemory(t, couple, [asset.id]);
    await report(t, couple, "memory", memory.id);
    return { t, asset };
  }

  /** Fails the first checksum run over the photo bytes, as a storage hiccup would. */
  function failPhotoChecksumOnce(size: number) {
    const digest = crypto.subtle.digest.bind(crypto.subtle);
    let failed = false;
    vi.spyOn(crypto.subtle, "digest").mockImplementation(async (algorithm: AlgorithmIdentifier, data: BufferSource) => {
      if (data.byteLength === size && !failed) {
        failed = true;
        throw new Error("storage hiccup");
      }
      return await digest(algorithm, data);
    });
  }

  test("the pool copies each snapshot asset to a second blob with the same bytes", async () => {
    const { t, asset } = await memorySetup();
    const row = await snapshotAssetRow(t);
    expect(row.copy_status).toBe("copied");
    expect(row.copy_completed_at).toBeDefined();
    expect(row.storage_id).toBeDefined();
    expect(row.storage_id).not.toBe(asset.storageId);
    const copy = await t.run(async (ctx) => await (await ctx.storage.get(row.storage_id!))!.text());
    expect(copy).toBe("photo-bytes");
    // A copied row has nothing left to copy.
    expect(await t.action(internal.moderation.copy_report_snapshot_asset, { p_snapshot_asset_id: row.id })).toBe(false);

    await resetCopy(t);
    expect(await t.action(internal.moderation.copy_report_snapshot_asset, { p_snapshot_asset_id: row.id })).toBe(true);
    expect(await snapshotAssetRow(t)).toMatchObject({ copy_status: "copied" });
  });

  test("a photo deleted while its report copy waits is queued once the copy is done", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const asset = await makeAsset(t, couple);
    const memory = await makeMemory(t, couple, [asset.id]);
    await report(t, couple, "memory", memory.id);
    const status = async () =>
      (await t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", asset.id)).unique()))
        ?.storage_delete_status;
    await t.run(async (ctx) => {
      const row = await ctx.db.query("memories").withIndex("by_uuid", (q) => q.eq("id", memory.id)).unique();
      await ctx.db.patch(row!._id, { deleted_at: new Date().toISOString() });
      await queueMemoryMediaAssetsIfOrphaned(ctx, memory.id);
    });
    // The copy still needs the file.
    expect(await status()).toBe("none");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await snapshotAssetRow(t)).copy_status).toBe("copied");
    expect(await status()).toBe("pending");
  });

  test("a portable restore can resume a retained copy once without changing its deadline", async () => {
    const { t: original, asset } = await queuedCopy();
    await act(original, (await snapshotAssetRow(original)).report_id, "dismiss");
    // Restore the report records and the source file without the component's queued jobs.
    const data = await original.run(async (ctx) => ({
      report: (await ctx.db.query("content_reports").unique())!,
      snapshot: (await ctx.db.query("report_snapshots").unique())!,
      copy: (await ctx.db.query("report_snapshot_assets").unique())!,
      source: (await ctx.db.query("media_assets").unique())!,
      bytes: await (await ctx.storage.get(asset.storageId))!.arrayBuffer(),
    }));
    await original.finishAllScheduledFunctions(vi.runAllTimers);
    const t = newTest();
    const fields = <T extends { _id: string; _creationTime: number }>({ _id, _creationTime, ...doc }: T) => doc;
    const sourceId = await t.run(async (ctx) => {
      const storageId = await ctx.storage.store(new Blob([data.bytes]));
      await ctx.db.insert("media_assets", { ...fields(data.source), storage_id: storageId });
      await ctx.db.insert("content_reports", fields(data.report));
      await ctx.db.insert("report_snapshots", fields(data.snapshot));
      await ctx.db.insert("report_snapshot_assets", fields(data.copy));
      return storageId;
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const before = await snapshotAssetRow(t);
    expect(before.copy_status).toBe("pending_copy");
    expect(before.delete_after).toBeDefined();
    const resume = () => t.mutation(internal.moderation.requeue_snapshot_copies_after_restore, {});
    expect(await resume()).toEqual({ queued: 1, skipped: 0, cursor: null });
    // A second operator run may overlap the first. Only one result may be attached.
    await resume();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const after = await snapshotAssetRow(t);
    expect(after.copy_status).toBe("copied");
    expect(after.delete_after).toBe(before.delete_after);
    expect(after.storage_id).not.toBe(sourceId);
    expect(await t.run(async (ctx) => (await ctx.storage.get(after.storage_id!))?.text())).toBe("photo-bytes");
    expect(await t.run((ctx) => ctx.db.system.query("_storage").collect())).toHaveLength(2);
    expect(await resume()).toEqual({ queued: 0, skipped: 0, cursor: null });
    expect(await snapshotAssetRow(t)).toEqual(after);
  });

  test("an empty page of expired copies does not hide a later pending copy", async () => {
    const { t, asset } = await memorySetup();
    await resetCopy(t);
    const row = await snapshotAssetRow(t);
    await t.run(async (ctx) => {
      const { _id, _creationTime, ...copy } = row;
      await ctx.db.patch(_id, { delete_after: START.toISOString() });
      for (let index = 1; index < 50; index++) {
        await ctx.db.insert("report_snapshot_assets", { ...copy, id: newUuid(), delete_after: START.toISOString() });
      }
      await ctx.db.insert("report_snapshot_assets", { ...copy, id: newUuid() });
    });
    let page = await t.mutation(internal.moderation.requeue_snapshot_copies_after_restore, {});
    expect(page.queued).toBe(0);
    expect(page.cursor).not.toBeNull();
    let skipped = page.skipped;
    while (page.cursor) {
      const cursor = page.cursor;
      page = await t.mutation(internal.moderation.requeue_snapshot_copies_after_restore, { cursor });
      expect(page.cursor).not.toBe(cursor);
      skipped += page.skipped;
    }
    expect(skipped).toBe(50);
    expect(page.queued).toBe(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const rows = await t.run((ctx) => ctx.db.query("report_snapshot_assets").collect());
    const copied = rows.filter(item => item.storage_id !== undefined);
    expect(copied).toHaveLength(1);
    expect(copied[0]).toMatchObject({ source_media_asset_id: asset.id, copy_status: "copied" });
    expect(copied[0].delete_after).toBeUndefined();
  });

  test.each(["migrated", "shared", "different id", "different owner", "deleted", "no report", "no snapshot",
    "outside snapshot", "disclosed", "expired", "missing deadline", "deleting evidence"])(
    "both the restore scan and a delayed job refuse an invalid copy (%s)", async (state) => {
      const { t, assetRow } = await memorySetup();
      await resetCopy(t);
      const row = await snapshotAssetRow(t);
      const source = (await assetRow())!;
      if (state === "missing deadline") await act(t, row.report_id, "dismiss");
      await t.run(async (ctx) => {
        switch (state) {
          case "migrated": return ctx.db.patch(source._id, { encrypted_descriptor: "sealed" });
          case "shared": return ctx.db.patch(source._id, { shared_encrypted_descriptor: "sealed" });
          case "different id": return ctx.db.patch(source._id, { id: newUuid() });
          case "different owner": return ctx.db.patch(source._id, { owner_user_id: newUuid() });
          case "deleted": return ctx.db.patch(source._id, { storage_delete_status: "deleted" });
          case "no report": return ctx.db.delete((await ctx.db.query("content_reports").first())!._id);
          case "no snapshot": return ctx.db.delete((await ctx.db.query("report_snapshots").first())!._id);
          case "outside snapshot": {
            const snapshot = (await ctx.db.query("report_snapshots").first())!;
            return ctx.db.patch(snapshot._id, { snapshot: { ...snapshot.snapshot, target: { media_asset_id: newUuid() } } });
          }
          case "disclosed": return ctx.db.patch(row._id, { provenance: "reporter_disclosed" });
          case "expired": return ctx.db.patch(row._id, { delete_after: START.toISOString() });
          case "missing deadline": {
            await ctx.db.patch((await ctx.db.query("report_snapshots").first())!._id, { delete_after: undefined });
            return ctx.db.patch(row._id, { delete_after: undefined });
          }
          case "deleting evidence": return ctx.db.patch(row._id, { storage_delete_status: "pending" });
        }
      });
      expect(await t.action(internal.moderation.copy_report_snapshot_asset, { p_snapshot_asset_id: row.id })).toBe(false);
      expect(await t.mutation(internal.moderation.requeue_snapshot_copies_after_restore, {}))
        .toEqual({ queued: 0, skipped: 1, cursor: null });
      await t.finishAllScheduledFunctions(vi.runAllTimers);
      expect((await snapshotAssetRow(t)).storage_id).toBeUndefined();
    },
  );

  test.each(["expired", "failed", "migrated", "wrong bytes"])(
    "the commit rejects a stale or invalid worker result (%s)", async (state) => {
      const { t, assetRow } = await memorySetup();
      await resetCopy(t);
      const row = await snapshotAssetRow(t);
      const source = (await assetRow())!;
      expect(await t.query(internal.moderation.get_report_snapshot_copy_source, { p_snapshot_asset_id: row.id }))
        .not.toBeNull();
      const copy = await t.run(async (ctx) => {
        if (state === "expired") await ctx.db.patch(row._id, { delete_after: START.toISOString() });
        if (state === "failed") await ctx.db.patch(row._id, { copy_status: "copy_failed" });
        if (state === "migrated") await ctx.db.patch(source._id, { encrypted_descriptor: "sealed" });
        return ctx.storage.store(new Blob([state === "wrong bytes" ? "other-bytes" : "photo-bytes"]));
      });
      expect(await t.mutation(internal.moderation.mark_report_snapshot_asset_copied, {
        p_snapshot_asset_id: row.id, p_storage_id: copy,
      })).toBe(false);
      expect((await snapshotAssetRow(t)).storage_id).toBeUndefined();
    },
  );

  test("a copy that fails once is tried again and succeeds", async () => {
    const { t, asset } = await queuedCopy();
    failPhotoChecksumOnce(asset.size);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const row = await snapshotAssetRow(t);
    expect(row.copy_status).toBe("copied");
    expect(row.storage_id).toBeDefined();
    expect(row.last_copy_error).toBeUndefined();
  });

  test("a changed source fails for good once the tries run out", async () => {
    const { t } = await queuedCopy();
    // The source file no longer matches the checksum recorded at report time.
    await t.run(async (ctx) => {
      const copy = (await ctx.db.query("report_snapshot_assets").collect())[0];
      await ctx.db.patch(copy._id, { sha256: "f".repeat(64) });
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers, 1000);
    const row = await snapshotAssetRow(t);
    expect(row.copy_status).toBe("copy_failed");
    expect(row.last_copy_error).toContain("source file checksum changed");
    expect(row.storage_id).toBeUndefined();
  });

  test("expired copies are deleted from storage and then purged with their snapshot", async () => {
    const { t, reportId } = await memorySetup();
    const copied = await snapshotAssetRow(t);
    expect(copied.copy_status).toBe("copied");

    // Nothing expires before the first moderation action sets delete_after.
    expect(await t.mutation(internal.moderation.cleanup_report_snapshots, {})).toMatchObject({
      storage: { deleted: 0 },
      purged: { snapshot_asset_rows_deleted: 0, snapshot_rows_deleted: 0 },
    });
    await act(t, reportId, "hide");
    vi.setSystemTime(new Date("2027-04-09T12:00:00.000Z"));

    const result = await t.mutation(internal.moderation.cleanup_report_snapshots, {});
    expect(result).toMatchObject({
      storage: { claimed: 1, deleted: 1, failed: 0 },
      purged: { snapshot_asset_rows_deleted: 1, snapshot_rows_deleted: 1 },
    });
    expect(await t.run(async (ctx) => (await ctx.storage.get(copied.storage_id!)) === null)).toBe(true);
    expect(await t.run((ctx) => ctx.db.query("report_snapshot_assets").collect())).toHaveLength(0);
    expect(await t.run((ctx) => ctx.db.query("report_snapshots").collect())).toHaveLength(0);
  });

  test("an expired copy whose tries ran out gets a new round six hours later", async () => {
    const { t, reportId } = await memorySetup();
    const copied = await snapshotAssetRow(t);
    await act(t, reportId, "hide");
    vi.setSystemTime(new Date("2027-04-09T12:00:00.000Z"));
    await t.run((ctx) =>
      ctx.db.patch(copied._id, {
        storage_delete_status: "failed",
        storage_delete_attempts: 5,
        updated_at: new Date().toISOString(),
      }),
    );

    // A storage retry needs the asset row alone. The first due cleanup must drop the content.
    expect(await t.mutation(internal.moderation.cleanup_report_snapshots, {})).toMatchObject({
      storage: { claimed: 0 },
      purged: { snapshot_asset_rows_deleted: 0, snapshot_rows_deleted: 1 },
    });
    expect(await t.run((ctx) => ctx.db.query("report_snapshots").collect())).toHaveLength(0);
    expect(await t.run((ctx) => ctx.db.system.get(copied.storage_id!))).not.toBeNull();
    vi.setSystemTime(new Date("2027-04-09T18:00:01.000Z"));
    expect(await t.mutation(internal.moderation.cleanup_report_snapshots, {})).toMatchObject({
      storage: { claimed: 1, deleted: 1 },
      purged: { snapshot_asset_rows_deleted: 1, snapshot_rows_deleted: 0 },
    });
    expect(await t.run((ctx) => ctx.db.system.get(copied.storage_id!))).toBeNull();
    expect(await t.run(async (ctx) => (await ctx.storage.get(copied.storage_id!)) === null)).toBe(true);
  });

  test("purge also drops uncopied rows whose retention ended", async () => {
    const { t, reportId } = await memorySetup();
    await resetCopy(t);
    await act(t, reportId, "hide");
    vi.setSystemTime(new Date("2027-04-09T12:00:00.000Z"));
    expect(await t.mutation(internal.moderation.purge_deleted_report_snapshots, {})).toEqual({
      snapshot_asset_rows_deleted: 1,
      snapshot_rows_deleted: 1,
    });
    await expect(t.mutation(internal.moderation.purge_deleted_report_snapshots, { p_limit: 5000 })).rejects.toThrow(
      /23514.*report snapshot purge limit is out of range/,
    );
  });
});

describe("storage of removed content", () => {
  type Target = { kind: string; id: string; aux?: string };
  const targets: Record<string, (t: TestConvex, couple: TestCouple, assetId: string) => Promise<Target>> = {
    "a memory": async (t, couple, assetId) => ({ kind: "memory", id: (await makeMemory(t, couple, [assetId])).id }),
    "a memory photo": async (t, couple, assetId) => ({
      kind: "memory_media",
      id: (await makeMemory(t, couple, [assetId])).mediaIds[0],
    }),
    "an answer": async (t, couple, assetId) => ({ kind: "daily_answer", id: (await makeDailyAnswer(t, couple, [assetId])).id }),
    "a chat message": async (t, couple, assetId) => ({ kind: "thread_message", id: (await makeChatMessage(t, couple, [assetId])).id }),
    "a chat photo": async (t, couple, assetId) => ({
      kind: "thread_message_media",
      id: (await makeChatMessage(t, couple, [assetId])).id,
      aux: assetId,
    }),
  };

  const stored = (t: TestConvex, storageId: Id<"_storage">) => t.run(async (ctx) => (await ctx.storage.get(storageId)) !== null);
  const deleteQueued = (t: TestConvex) => t.mutation(internal.media.cleanup_media_storage, {});

  for (const [name, makeTarget] of Object.entries(targets)) {
    test(`removing ${name} deletes its file once the report's copy is made`, async () => {
      const t = newTest();
      const couple = await createCouple(t);
      const asset = await makeAsset(t, couple);
      const target = await makeTarget(t, couple, asset.id);
      const reportId = await report(t, couple, target.kind, target.id, { p_target_aux_id: target.aux ?? null });
      await act(t, reportId, "remove");

      // The report's copy still needs the file.
      await deleteQueued(t);
      expect(await stored(t, asset.storageId)).toBe(true);

      await t.finishAllScheduledFunctions(vi.runAllTimers);
      const [copy] = await t.run((ctx) => ctx.db.query("report_snapshot_assets").collect());
      expect(copy.copy_status).toBe("copied");
      await deleteQueued(t);
      expect(await stored(t, asset.storageId)).toBe(false);
      expect(await stored(t, copy.storage_id!)).toBe(true);
    });
  }

  test("delete_storage on a profile deletes its photo", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const asset = await makeAsset(t, couple, { bucket: "profile-photos" });
    await t.run(async (ctx) => {
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", couple.first.userId)).unique();
      await ctx.db.patch(profile!._id, { profile_photo_asset_id: asset.id });
    });
    const reportId = await report(t, couple, "profile", couple.first.userId);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    await act(t, reportId, "delete_storage");
    await deleteQueued(t);
    expect(await stored(t, asset.storageId)).toBe(false);
  });

  test("a hidden memory still holds its photo", async () => {
    const { t, reportId, asset, assetRow } = await memorySetup();
    await act(t, reportId, "hide");
    await t.run(async (ctx) => {
      const row = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", asset.id)).unique();
      await ctx.db.patch(row!._id, { storage_delete_status: "pending" });
    });
    await deleteQueued(t);
    expect(await stored(t, asset.storageId)).toBe(true);
    expect(await assetRow()).toMatchObject({ storage_delete_status: "failed", last_storage_delete_error: "media is still in use" });
  });
});
