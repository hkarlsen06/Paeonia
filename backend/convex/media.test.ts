import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import {
  endCouple, failure, op, photo, sealedCouple, sealedReservation, setMediaEnv, storeBlob, uploadAsset, widgetPayloadArgs,
  type SealingUser, type UploadSpec,
} from "./media.testing";
import { MEDIA_STORAGE_LIMIT_BYTES } from "./lib/mediaStorage";
import { rateLimiter } from "./lib/rateLimits";
import { createSignedInUser, drainRateLimit, newTest, rateLimitValue, transactionClock, transactionNow, type TestConvex, type TestUser } from "./test.setup";

type Couple = Awaited<ReturnType<typeof sealedCouple>>;

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const asset = (t: TestConvex, id: string) =>
  t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", id)).unique());

/** A sealed reservation of a memory photo by `user`, with `overrides` on its plain fields. */
function reserveArgs(couple: Couple, overrides: Record<string, unknown> = {}, user: SealingUser = couple.first) {
  return sealedReservation(user, couple.coupleId, overrides);
}

/** Reserves an asset and uploads bytes, without finalizing. The descriptor is sealed again for each `finalize`. */
async function reserveAndStore(
  couple: Couple, user: SealingUser = couple.first, bytes: Uint8Array = crypto.getRandomValues(new Uint8Array(512)),
) {
  const { t } = couple;
  const reserve = await reserveArgs(couple, {}, user);
  const [row] = await user.as.mutation(api.media.create_pending_media_upload, reserve);
  const storageId = await storeBlob(t, bytes, "application/octet-stream");
  const sha = await sha256Hex(bytes);
  const object = `${reserve.p_media_asset_id}:${reserve.p_reserved_parent_id}:image`;
  const finalize = async (overrides: Record<string, unknown> = {}) => {
    const size = (overrides.p_byte_size as number | undefined) ?? bytes.length;
    const checksum = (overrides.p_sha256_hex as string | undefined) ?? sha;
    return {
      ...op(),
      p_media_asset_id: row.media_asset_id,
      p_reserved_by_client_operation_id: reserve.p_client_operation_id,
      p_bucket: row.bucket,
      p_storage_path: row.storage_path,
      p_storage_id: storageId,
      p_reserved_parent_kind: "memory_media",
      p_reserved_parent_id: reserve.p_reserved_parent_id,
      p_upload_purpose: "memory_photo",
      p_media_type: "image",
      p_mime_type: "application/octet-stream",
      p_byte_size: size,
      p_sha256_hex: checksum,
      p_encrypted_descriptor: await user.seal(
        "media_memory_photo", object, `${reserve.p_client_operation_id}:${size}:${checksum}`, "descriptor",
      ),
      ...overrides,
    };
  };
  return { row, reserve, storageId, bytes, parentId: reserve.p_reserved_parent_id, finalize, sha };
}

/** A sealed memory of the couple that holds `assetIds`. */
async function createMemory(couple: Couple, assetIds: string[], title = "Trip") {
  const memoryId = newUuid();
  const write = op();
  await couple.first.as.mutation(api.memories.create_memory, {
    ...write,
    p_memory_id: memoryId,
    p_title: await couple.first.seal("memory_title", memoryId, write.p_client_operation_id, title),
    p_memory_date: "2026-10-01",
    p_media_asset_ids: assetIds,
  });
  return memoryId;
}

describe("create_pending_media_upload", () => {
  test("refuses a plaintext reservation, and a sealed one that names a plaintext file", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const sealed = await reserveArgs(couple);
    const { p_encrypted_reservation: _sealed, ...plaintext } = sealed;
    for (const args of [
      plaintext,
      { ...plaintext, p_file_extension: "jpg" },
      { ...sealed, p_file_extension: "jpg" },
      { ...sealed, p_encrypted_reservation: "plain text" },
    ]) {
      await expect(couple.first.as.mutation(api.media.create_pending_media_upload, args)).rejects.toThrow(/42501/);
    }
    expect(await t.run((ctx) => ctx.db.query("media_assets").collect())).toEqual([]);
  });

  test("rejects a forged envelope as a description, and a plaintext one", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    for (const description of ["p1.g.forged", "A red boat by the pier"]) {
      await expect(couple.first.as.mutation(api.media.create_pending_media_upload, {
        ...(await reserveArgs(couple)), p_accessibility_text: description,
      })).rejects.toThrow();
    }
    expect(await t.run((ctx) => ctx.db.query("media_assets").collect())).toEqual([]);
  });

  test("keeps authored attachment text on an idempotent reservation and refuses outsiders", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const outsider = await createSignedInUser(t);
    const base = await reserveArgs(couple);
    const description = (text: string) =>
      couple.first.seal("media_description", base.p_media_asset_id, base.p_client_operation_id, text, "g");
    const args = { ...base, p_accessibility_text: await description("En rød båt ved bryggen") };
    await expect(outsider.as.mutation(api.media.create_pending_media_upload, args)).rejects.toThrow(/42501/);
    await expect(t.mutation(api.media.create_pending_media_upload, args)).rejects.toThrow(/42501/);
    const [first] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    const [replayed] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    expect(replayed.media_asset_id).toBe(first.media_asset_id);
    expect(await asset(t, first.media_asset_id)).toMatchObject({ accessibility_text: args.p_accessibility_text });
    await expect(couple.first.as.mutation(api.media.create_pending_media_upload, {
      ...args, p_accessibility_text: await description("Different description"),
    })).rejects.toThrow(/23505/);
  });

  test("returns the reservation and an upload URL, and stores a pending asset", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const rows = await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
    expect(rows).toHaveLength(1);
    const [row] = rows;
    expect(row.bucket).toBe("couple-media");
    expect(row.storage_path).toBe(`${couple.coupleId}/image/${row.media_asset_id}.bin`);
    expect(row.upload_url).toMatch(/^https:\/\//);
    expect(Date.parse(row.upload_expires_at) - await transactionNow(t)).toBe(3_600_000);
    const stored = await asset(t, row.media_asset_id);
    expect(stored).toMatchObject({
      owner_user_id: couple.first.userId,
      couple_id: couple.coupleId,
      upload_status: "pending",
      storage_delete_status: "none",
      expected_bucket: "couple-media",
      expected_media_type: "image",
    });
  });

  test("takes the asset id the app chose, and refuses a taken id and outsiders", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const outsider = await createSignedInUser(t);
    const chosen = newUuid();
    const args = await reserveArgs(couple, { p_media_asset_id: chosen });
    await expect(outsider.as.mutation(api.media.create_pending_media_upload, args)).rejects.toThrow(/42501/);
    const [row] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    expect(row.media_asset_id).toBe(chosen);
    expect(row.storage_path).toBe(`${couple.coupleId}/image/${chosen}.bin`);
    const [replayed] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    expect(replayed.media_asset_id).toBe(chosen);
    await expect(couple.second.as.mutation(
      api.media.create_pending_media_upload,
      await reserveArgs(couple, { p_media_asset_id: chosen }, couple.second),
    )).rejects.toThrow(/42501/);
    await expect(couple.first.as.mutation(
      api.media.create_pending_media_upload,
      await reserveArgs(couple, { p_media_asset_id: "not-a-uuid" }),
    )).rejects.toThrow();
    expect(await t.run((ctx) => ctx.db.query("media_assets").collect())).toHaveLength(1);
  });

  test("a replay returns the same asset with a fresh upload URL", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const args = await reserveArgs(couple);
    const [first] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    const [second] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    expect(second.media_asset_id).toBe(first.media_asset_id);
    expect(second.storage_path).toBe(first.storage_path);
    expect(second.upload_status).toBe("pending");
    expect(second.upload_url).toMatch(/^https:\/\//);
    expect(await t.run((ctx) => ctx.db.query("media_assets").collect())).toHaveLength(1);
  });

  test("a replay after losing couple access gets no upload URL", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const args = await reserveArgs(couple);
    await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    await t.run(async (ctx) => {
      const member = await ctx.db
        .query("couple_members")
        .filter((q) => q.eq(q.field("user_id"), couple.first.userId))
        .first();
      await ctx.db.patch(member!._id, { status: "left", left_at: new Date().toISOString() });
    });
    await expect(couple.first.as.mutation(api.media.create_pending_media_upload, args)).rejects.toThrow(/42501/);
  });

  test("a replay after finalize says the asset is finalized, so a retried send skips the upload", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const finalizeArgs = await up.finalize();
    const [finalized] = await couple.first.as.mutation(api.media.finalize_media_upload, finalizeArgs);
    // Sending the answer failed after finalize, so the app replays the reservation.
    vi.setSystemTime(new Date("2026-10-10T14:00:00.000Z"));
    const [replay] = await couple.first.as.mutation(api.media.create_pending_media_upload, up.reserve);
    expect(replay).toMatchObject({
      media_asset_id: up.row.media_asset_id,
      storage_path: up.row.storage_path,
      upload_status: "finalized",
    });
    // The file is there, so a replay cannot get a URL to upload another one.
    expect(replay.upload_url).toBeUndefined();
    expect(await couple.first.as.mutation(api.media.finalize_media_upload, finalizeArgs)).toEqual([finalized]);
    expect(await asset(t, up.row.media_asset_id)).toMatchObject({ upload_status: "finalized", storage_id: up.storageId });
  });

  test("a replay renews a reservation that ran out before the upload", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    // Past the expiry, before the cleanup job runs.
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    const [renewed] = await couple.first.as.mutation(api.media.create_pending_media_upload, up.reserve);
    expect(renewed).toMatchObject({ media_asset_id: up.row.media_asset_id, upload_expires_at: "2026-10-10T14:00:01.000Z" });
    // After the cleanup job marked it expired.
    vi.setSystemTime(new Date("2026-10-10T15:00:00.000Z"));
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ expired: 1 });
    const [again] = await couple.first.as.mutation(api.media.create_pending_media_upload, up.reserve);
    expect(again).toMatchObject({ media_asset_id: up.row.media_asset_id, upload_expires_at: "2026-10-10T16:00:00.000Z" });
    expect(await asset(t, up.row.media_asset_id)).toMatchObject({ upload_status: "pending", storage_delete_status: "none" });
    expect((await asset(t, up.row.media_asset_id))?.deleted_at).toBeUndefined();
    const [finalized] = await couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize());
    expect(finalized.upload_status).toBe("finalized");
  });

  test("the same operation id with a different request is rejected", async () => {
    const couple = await sealedCouple();
    const args = await reserveArgs(couple);
    await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    const error = await failure(
      couple.first.as.mutation(api.media.create_pending_media_upload, {
        ...args,
        p_encrypted_reservation: await couple.first.seal(
          "media_reserve_memory_photo",
          `${args.p_media_asset_id}:${args.p_reserved_parent_id}:image`, args.p_client_operation_id, "1",
        ),
      }),
    );
    expect(error).toEqual({ code: "23505", message: "client operation replay hash mismatch" });
  });

  test.each([
    ["a purpose the parent kind does not allow", { p_reserved_parent_kind: "daily_answer_media" }, "23514", "relationship media upload contract is invalid"],
    [
      "a video for a daily answer",
      { p_reserved_parent_kind: "daily_answer_media", p_upload_purpose: "daily_answer_media", p_media_type: "video" },
      "23514",
      "relationship media upload contract is invalid",
    ],
    ["an expiry in the next five minutes", { p_upload_expires_at: "2026-10-10T12:04:00.000Z" }, "23514", "upload expiration is out of range"],
    ["an expiry more than two hours away", { p_upload_expires_at: "2026-10-10T14:01:00.000Z" }, "23514", "upload expiration is out of range"],
    ["a path context that is not an object", { p_path_context: [1] }, "23514", "path context must be an object"],
  ])("rejects %s", async (_name, overrides, code, message) => {
    const couple = await sealedCouple();
    const error = await failure(
      couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple, overrides)),
    );
    expect(error).toEqual({ code, message });
  });

  test("refuses a purpose nobody supports, and a report snapshot, with nothing stored", async () => {
    const couple = await sealedCouple();
    for (const purpose of ["banner", "report_snapshot"]) {
      await expect(couple.first.as.mutation(
        api.media.create_pending_media_upload, await reserveArgs(couple, { p_upload_purpose: purpose }),
      )).rejects.toThrow();
    }
    expect(await couple.t.run((ctx) => ctx.db.query("media_assets").collect())).toEqual([]);
  });

  test("puts a sealed profile photo under the user id, private to its owner", async () => {
    const couple = await sealedCouple();
    const user = couple.first;
    const [row] = await user.as.mutation(api.media.create_pending_media_upload, await sealedReservation(user, undefined, {
      p_reserved_parent_kind: "profile_photo",
      p_reserved_parent_id: user.userId,
      p_upload_purpose: "profile_photo",
    }));
    expect(row.bucket).toBe("profile-photos");
    expect(row.storage_path).toBe(`${user.userId}/${row.media_asset_id}.bin`);
    const stored = await asset(couple.t, row.media_asset_id);
    expect(stored?.couple_id).toBeUndefined();
  });

  test("a profile photo must be reserved for the caller's own id", async () => {
    const couple = await sealedCouple();
    const user = couple.first;
    const error = await failure(
      user.as.mutation(api.media.create_pending_media_upload, await sealedReservation(user, undefined, {
        p_reserved_parent_kind: "profile_photo",
        p_reserved_parent_id: newUuid(),
        p_upload_purpose: "profile_photo",
      })),
    );
    expect(error).toEqual({ code: "23514", message: "profile photo upload contract is invalid" });
  });

  test("widget drawings need a canvas id and are stored under the revision id", async () => {
    const couple = await sealedCouple();
    const base = {
      p_reserved_parent_kind: "widget_drawing_revision",
      p_upload_purpose: "widget_drawing_payload",
      p_media_type: "drawing_payload",
    };
    const revisionId = newUuid();
    const canvasId = newUuid();
    expect(
      await failure(couple.first.as.mutation(
        api.media.create_pending_media_upload, await reserveArgs(couple, { ...base, p_reserved_parent_id: revisionId }),
      )),
    ).toEqual({ code: "23514", message: "widget drawing uploads require a canvas id" });
    const [row] = await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple, {
      ...base,
      p_reserved_parent_id: revisionId,
      p_path_context: { canvas_id: canvasId.toUpperCase() },
    }));
    expect(row.bucket).toBe("widget-drawings");
    expect(row.storage_path).toBe(`${couple.coupleId}/${canvasId}/revisions/${revisionId}/drawing.bin`);
  });

  test("requires an active, entitled couple member", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const stranger = await createSignedInUser(t);
    const denied = { code: "42501", message: "active entitled couple access is required" };
    await expect(
      stranger.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple)),
    ).rejects.toThrow(/42501/);
    const grants = await t.run((ctx) => ctx.db.query("entitlement_grants").collect());
    await t.run(async (ctx) => {
      for (const grant of grants) await ctx.db.delete(grant._id);
    });
    expect(
      await failure(couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple))),
    ).toEqual(denied);
    await t.run(async (ctx) => {
      for (const { _id: _discard, _creationTime: _time, ...grant } of grants) await ctx.db.insert("entitlement_grants", grant);
    });
    await endCouple(t, couple.coupleId, couple.first.userId);
    await expect(
      couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple)),
    ).rejects.toThrow(/42501/);
    await expect(
      couple.second.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple, {}, couple.second)),
    ).rejects.toThrow(/42501/);
  });

  test("requires a signed-in user", async () => {
    const couple = await sealedCouple();
    const error = await failure(couple.t.mutation(api.media.create_pending_media_upload, await reserveArgs(couple)));
    expect(error).toEqual({ code: "42501", message: "authenticated user required" });
  });
});

describe("finalize_media_upload", () => {
  test("a stored success cannot finalize a replay after losing access", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const args = await up.finalize();
    await couple.first.as.mutation(api.media.finalize_media_upload, args);
    await endCouple(t, couple.coupleId, couple.first.userId);
    await expect(couple.first.as.mutation(api.media.finalize_media_upload, args)).rejects.toThrow(/42501/);
  });

  test("finalizes an upload and records what the blob holds", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const rows = await couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_sha256_hex: up.sha.toUpperCase() }));
    const timestamp = await transactionClock(t);
    expect(rows).toEqual([
      { media_asset_id: up.row.media_asset_id, upload_status: "finalized", upload_finalized_at: timestamp("2026-10-10T12:00:00.000Z") },
    ]);
    const stored = await asset(t, up.row.media_asset_id);
    expect(stored).toMatchObject({
      upload_status: "finalized",
      mime_type: "application/octet-stream",
      byte_size: up.bytes.length,
      sha256: up.sha,
      storage_id: up.storageId,
    });
    expect(stored?.encrypted_descriptor).toBeDefined();
    expect(stored?.width).toBeUndefined();
  });

  test("rejects a blob whose size differs from the declared size, then accepts a correct retry", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const error = await failure(
      couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_byte_size: up.bytes.length + 1 })),
    );
    expect(error).toEqual({ code: "23514", message: "byte size is out of range" });
    expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("pending");
    await couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize());
    expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("finalized");
  });

  test("rejects a blob that another upload or a data export already holds", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const first = await reserveAndStore(couple);
    await couple.first.as.mutation(api.media.finalize_media_upload, await first.finalize());
    const exported = await reserveAndStore(couple);
    await t.run((ctx) => ctx.db.insert("data_export_chunks", {
      id: newUuid(), export_id: newUuid(), source_table: "memories", group: "shared", chunk_index: 0, row_count: 1,
      size: exported.bytes.length, crc: 0, byte_size: exported.bytes.length,
      storage_id: exported.storageId as Id<"_storage">, created_at: "2026-10-10T12:00:00.000Z",
    }));
    for (const [up, taken] of [[await reserveAndStore(couple, couple.first, first.bytes), first], [exported, exported]] as const) {
      expect((await failure(
        couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_storage_id: taken.storageId })),
      )).code).toBe("23505");
      expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("pending");
    }
  });

  test("rejects a blob stored under another content type, and a plain content type", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const wrongType = await storeBlob(t, up.bytes, "text/html");
    expect(await failure(
      couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_storage_id: wrongType })),
    )).toEqual({ code: "23514", message: "mime type does not match media type" });
    const noType = await storeBlob(t, up.bytes, "");
    expect((await failure(
      couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_storage_id: noType })),
    )).message).toBe("mime type does not match media type");
    for (const mime of ["image/png", "image/jpeg"]) {
      await expect(couple.first.as.mutation(
        api.media.finalize_media_upload, await up.finalize({ p_mime_type: mime }),
      )).rejects.toThrow(/42501/);
    }
    expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("pending");
  });

  test("rejects bytes that do not match the declared checksum", async () => {
    const couple = await sealedCouple();
    const up = await reserveAndStore(couple);
    const error = await failure(
      couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_sha256_hex: "0".repeat(64) })),
    );
    expect(error).toEqual({ code: "23514", message: "uploaded file does not match its sha256 checksum" });
  });

  test("a storage id that is not an id is reported as a missing upload", async () => {
    const couple = await sealedCouple();
    const up = await reserveAndStore(couple);
    const error = await failure(
      couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_storage_id: "not an id" })),
    );
    expect(error).toEqual({ code: "22023", message: "reserved storage object was not found" });
  });

  test("rejects an upload that never happened and a blob already used by another asset", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const missing = await t.run(async (ctx) => {
      const id = await ctx.storage.store(new Blob(["x"]));
      await ctx.storage.delete(id);
      return id;
    });
    expect(
      await failure(couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize({ p_storage_id: missing }))),
    ).toEqual({ code: "22023", message: "reserved storage object was not found" });

    await couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize());
    const other = await reserveAndStore(couple);
    const reuse = await failure(
      couple.first.as.mutation(
        api.media.finalize_media_upload,
        await other.finalize({ p_sha256_hex: up.sha, p_storage_id: up.storageId, p_byte_size: up.bytes.length }),
      ),
    );
    expect(reuse.code).toBe("23505");
  });

  test("a replay returns the stored result, and different metadata is rejected", async () => {
    const couple = await sealedCouple();
    const up = await reserveAndStore(couple);
    const args = await up.finalize();
    const [first] = await couple.first.as.mutation(api.media.finalize_media_upload, args);
    vi.setSystemTime(new Date("2026-10-10T12:30:00.000Z"));
    const [replay] = await couple.first.as.mutation(api.media.finalize_media_upload, args);
    expect(replay).toEqual(first);

    const [again] = await couple.first.as.mutation(api.media.finalize_media_upload, { ...args, ...op() });
    expect(again).toEqual(first);

    // Another envelope for the same file is another description of it.
    const changed = await failure(
      couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize()),
    );
    expect(changed).toEqual({ code: "23505", message: "finalized media metadata cannot be changed" });
  });

  test("rejects an expired reservation without changing it", async () => {
    const couple = await sealedCouple();
    const up = await reserveAndStore(couple);
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    const error = await failure(couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize()));
    expect(error).toEqual({ code: "22023", message: "media upload reservation is expired" });
  });

  test("checks ownership, the reservation, and the media rules", async () => {
    const couple = await sealedCouple();
    const up = await reserveAndStore(couple);
    const finalize = async (user: TestUser, overrides: Record<string, unknown>) =>
      failure(user.as.mutation(api.media.finalize_media_upload, await up.finalize(overrides)));
    expect(await finalize(couple.second, {})).toEqual({ code: "42501", message: "media asset is owned by another user" });
    expect(await finalize(couple.first, { p_media_asset_id: newUuid() })).toEqual({
      code: "22023",
      message: "media asset was not found",
    });
    expect(await finalize(couple.first, { p_storage_path: "elsewhere.bin" })).toEqual({
      code: "23514",
      message: "finalize request does not match the reserved upload",
    });
    expect(await finalize(couple.first, { p_sha256_hex: "abc" })).toEqual({
      code: "22023",
      message: "sha256 must be a 64 character hex string",
    });
    expect(await finalize(couple.first, { p_byte_size: 20_000_000 })).toEqual({
      code: "23514",
      message: "byte size is out of range",
    });
  });

  test("refuses a plaintext finalize, and a sealed one that carries dimensions", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    const sealed = await up.finalize();
    const { p_encrypted_descriptor: _descriptor, ...plaintext } = sealed;
    for (const args of [
      plaintext,
      { ...plaintext, p_mime_type: "image/jpeg", p_width: 10, p_height: 10 },
      { ...sealed, p_width: 10, p_height: 10 },
      { ...sealed, p_duration_ms: 900 },
      { ...sealed, p_encrypted_descriptor: "plain text" },
    ]) {
      await expect(couple.first.as.mutation(api.media.finalize_media_upload, args)).rejects.toThrow(/42501/);
    }
    expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("pending");
  });
});

describe("get_media_signed_url and GET /media", () => {
  async function memoryWithPhoto(t: TestConvex, couple: Couple) {
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await createMemory(couple, [up.assetId]);
    return up;
  }

  const pathOf = (signedUrl: string) => {
    const url = new URL(signedUrl);
    return `${url.pathname}${url.search}`;
  };

  test("returns the SQL columns plus a signed URL that serves the file", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const [row] = await couple.second.as.mutation(api.media.get_media_signed_url, {
      p_media_asset_id: up.assetId.toUpperCase(),
      p_expires_in_seconds: 600,
    });
    expect(row).toMatchObject({
      media_asset_id: up.assetId,
      bucket: "couple-media",
      storage_path: up.storagePath,
      expires_in_seconds: 600,
      signed_url_expires_at: "2026-10-10T12:10:00.000Z",
    });
    expect(row.signed_url.startsWith("https://actions.example.test/media?asset=")).toBe(true);

    const response = await t.fetch(pathOf(row.signed_url));
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(response.headers.get("Accept-Ranges")).toBe("bytes");
    expect(response.headers.get("Cache-Control")).toMatch(/^private/);
    expect(response.headers.get("Content-Length")).toBe(String(up.bytes.length));
    expect(new Uint8Array(await response.arrayBuffer())).toEqual(up.bytes);
  });

  test("serves byte ranges for resumable media downloads and rejects out-of-bounds ranges", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const [row] = await couple.first.as.mutation(api.media.get_media_signed_url, {
      p_media_asset_id: up.assetId,
    });
    const partial = await t.fetch(pathOf(row.signed_url), { headers: { Range: "bytes=2-5" } });
    expect(partial.status).toBe(206);
    expect(partial.headers.get("Content-Range")).toBe(`bytes 2-5/${up.bytes.length}`);
    expect(partial.headers.get("Content-Length")).toBe("4");
    expect(new Uint8Array(await partial.arrayBuffer())).toEqual(up.bytes.slice(2, 6));

    const openEnded = await t.fetch(pathOf(row.signed_url), { headers: { Range: `bytes=${up.bytes.length - 3}-` } });
    expect(openEnded.status).toBe(206);
    expect(new Uint8Array(await openEnded.arrayBuffer())).toEqual(up.bytes.slice(up.bytes.length - 3));

    const invalid = await t.fetch(pathOf(row.signed_url), { headers: { Range: `bytes=${up.bytes.length + 10}-` } });
    expect(invalid.status).toBe(416);
    expect(invalid.headers.get("Content-Range")).toBe(`bytes */${up.bytes.length}`);
  });

  test("an expired link is refused", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const [row] = await couple.first.as.mutation(api.media.get_media_signed_url, {
      p_media_asset_id: up.assetId,
      p_expires_in_seconds: 60,
    });
    vi.setSystemTime(new Date("2026-10-10T12:00:59.000Z"));
    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(200);
    vi.setSystemTime(new Date("2026-10-10T12:01:01.000Z"));
    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(403);
  });

  test("a tampered link is refused", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const other = await memoryWithPhoto(t, couple);
    const [row] = await couple.first.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId });
    const url = new URL(row.signed_url);
    const withParam = (name: string, value: string) => {
      const copy = new URL(url);
      copy.searchParams.set(name, value);
      return `${copy.pathname}${copy.search}`;
    };
    const exp = Number(url.searchParams.get("exp"));
    expect((await t.fetch(withParam("exp", String(exp + 3600)))).status).toBe(403);
    expect((await t.fetch(withParam("asset", other.assetId))).status).toBe(403);
    const sig = url.searchParams.get("sig")!;
    expect((await t.fetch(withParam("sig", `${sig.slice(0, 63)}${sig.endsWith("0") ? "1" : "0"}`))).status).toBe(403);
    expect((await t.fetch(withParam("sig", "0".repeat(64)))).status).toBe(403);
    expect((await t.fetch(withParam("sig", ""))).status).toBe(403);
    expect((await t.fetch(withParam("asset", "not-a-uuid"))).status).toBe(400);
    expect((await t.fetch("/media")).status).toBe(400);
    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(200);
  });

  test("a signed link stops working once the file is deleted", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const [row] = await couple.first.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId });
    await t.run(async (ctx) => {
      const found = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", up.assetId)).unique();
      await ctx.db.patch(found!._id, { storage_delete_status: "pending", deleted_at: new Date().toISOString() });
    });
    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(404);
  });

  test("a signed link stops working once the relationship ends", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const [row] = await couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId });
    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(200);
    await couple.first.as.mutation(api.relationship.leave_relationship, op());
    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(404);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a profile photo link keeps working after the relationship ends", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const own = await uploadAsset(t, couple.second, {
      kind: "profile_photo",
      purpose: "profile_photo",
      mediaType: "image",
      extension: "jpg",
      mime: "image/jpeg",
      parentId: couple.second.userId,
    });
    const [row] = await couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: own.assetId });

    await couple.first.as.mutation(api.relationship.leave_relationship, op());

    expect((await t.fetch(pathOf(row.signed_url))).status).toBe(200);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("rejects an expiry outside 60 to 3600 seconds", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    for (const seconds of [59, 3601, 1.5]) {
      expect(
        await failure(couple.first.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId, p_expires_in_seconds: seconds })),
      ).toEqual({ code: "23514", message: "signed URL expiration is out of range" });
    }
  });

  test("refuses everyone who may not read the asset", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    const pending = (await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple)))[0];
    const stranger = await createSignedInUser(t);
    const unavailable = { code: "42501", message: "media asset is not available" };
    const read = (user: TestUser, id: string) => failure(user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: id }));

    expect(await read(stranger, up.assetId)).toEqual(unavailable);
    expect(await read(couple.first, pending.media_asset_id)).toEqual(unavailable);
    expect(await read(couple.first, newUuid())).toEqual(unavailable);

    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await read(couple.first, up.assetId)).toEqual(unavailable);
    expect(await read(couple.second, up.assetId)).toEqual(unavailable);
  });

  test("an unentitled couple cannot read its media", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await memoryWithPhoto(t, couple);
    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    const error = await failure(couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId }));
    expect(error).toEqual({ code: "42501", message: "media asset is not available" });
  });

  test("a media asset not linked to a live memory is not readable", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    expect(
      await failure(couple.first.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId })),
    ).toEqual({ code: "42501", message: "media asset is not available" });
  });

  test("a widget drawing payload is readable by the couple only", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const stranger = await createSignedInUser(t);
    const [canvas] = await couple.first.as.mutation(api.widget.get_or_create_widget_canvas, {});
    const revisionId = newUuid();
    const up = await uploadAsset(t, couple.first, {
      kind: "widget_drawing_revision",
      purpose: "widget_drawing_payload",
      mediaType: "drawing_payload",
      extension: "bin",
      mime: "application/octet-stream",
      parentId: revisionId,
      coupleId: couple.coupleId,
      canvasId: canvas.canvas_id,
    });
    const read = (user: TestUser) => user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId });
    expect(await failure(read(couple.second))).toMatchObject({ code: "42501" });
    await couple.first.as.mutation(api.widget.submit_widget_drawing_revision, {
      ...op(),
      p_canvas_id: canvas.canvas_id,
      p_parent_revision_id: null,
      ...(await widgetPayloadArgs(couple.first, up, couple.coupleId)),
    });
    const [row] = await read(couple.second);
    expect(row).toMatchObject({ bucket: "widget-drawings" });
    const served = await t.fetch(pathOf(row.signed_url));
    expect(served.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(await failure(read(stranger))).toMatchObject({ code: "42501" });
  });

  test("a daily answer photo is readable once the viewer has answered too", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const answerId = newUuid();
    const up = await uploadAsset(t, couple.first, { ...photo(couple.coupleId, "daily_answer_media", "daily_answer_media"), parentId: answerId });
    const instanceId = newUuid();
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      const dayId = newUuid();
      await ctx.db.insert("couple_days", {
        id: dayId, couple_id: couple.coupleId, local_date: "2026-10-10", anchor_time_zone_id: "UTC",
        starts_at: "2026-10-10T00:00:00.000Z", ends_at: "2026-10-11T00:00:00.000Z", created_at: now,
      });
      await ctx.db.insert("daily_question_instances", {
        id: instanceId, couple_day_id: dayId, couple_id: couple.coupleId, question_id: newUuid(), question_version_id: newUuid(),
        status: "active", created_at: now,
      });
      await ctx.db.insert("daily_question_answers", {
        id: answerId, instance_id: instanceId, user_id: couple.first.userId, moderation_status: "visible", created_at: now, updated_at: now,
      });
      await ctx.db.insert("daily_answer_media", { answer_id: answerId, media_asset_id: up.assetId, sort_order: 1 });
    });
    const read = (user: TestUser) => user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId });
    expect(await read(couple.first)).toHaveLength(1);
    expect(await failure(read(couple.second))).toMatchObject({ code: "42501" });
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("daily_question_answers", {
        id: newUuid(), instance_id: instanceId, user_id: couple.second.userId, moderation_status: "visible", created_at: now, updated_at: now,
      });
    });
    expect(await read(couple.second)).toHaveLength(1);
  });

  test("a profile photo is readable by its owner and the partner only", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const stranger = await createSignedInUser(t);
    const spec: UploadSpec = {
      kind: "profile_photo",
      purpose: "profile_photo",
      mediaType: "image",
      extension: "jpg",
      mime: "image/jpeg",
      parentId: couple.first.userId,
    };
    const up = await uploadAsset(t, couple.first, spec);
    const read = (user: TestUser) => user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId });

    expect(await read(couple.first)).toHaveLength(1);
    expect(await failure(read(couple.second))).toMatchObject({ code: "42501" });

    // The owner shares the photo with the couple under the epoch's key, and the profile shows it.
    await t.run(async (ctx) => {
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", couple.first.userId)).unique();
      await ctx.db.patch(profile!._id, { profile_photo_asset_id: up.assetId });
      const stored = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", up.assetId)).unique();
      await ctx.db.patch(stored!._id, {
        shared_encrypted_descriptor: await couple.first.seal("media_share_profile_photo", `${up.assetId}:${couple.first.userId}:image`, newUuid(), "shared"),
      });
    });
    expect(await read(couple.second)).toHaveLength(1);
    expect(await failure(read(stranger))).toMatchObject({ code: "42501" });

    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(read(couple.second))).toMatchObject({ code: "42501" });
  });
});

describe("mark_media_for_deletion", () => {
  async function profilePhoto(t: TestConvex, user: TestUser) {
    return await uploadAsset(t, user, {
      kind: "profile_photo",
      purpose: "profile_photo",
      mediaType: "image",
      extension: "jpg",
      mime: "image/jpeg",
      parentId: user.userId,
    });
  }

  test("queues an unreferenced profile photo and nothing else", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await profilePhoto(t, couple.first);
    const mark = (user: TestUser, id: string) => user.as.mutation(api.media.mark_media_for_deletion, { p_media_asset_id: id });

    expect(await mark(couple.second, up.assetId)).toBe(false);
    expect(await mark(couple.first, newUuid())).toBe(false);
    expect(await mark(couple.first, up.assetId)).toBe(true);
    const timestamp = await transactionClock(t);
    expect(await asset(t, up.assetId)).toMatchObject({ storage_delete_status: "pending", deleted_at: timestamp("2026-10-10T12:00:00.000Z") });
    expect(await mark(couple.first, up.assetId)).toBe(true);
  });

  test("keeps a photo the profile still uses", async () => {
    const { t, first: user } = await sealedCouple();
    const up = await profilePhoto(t, user);
    await t.run(async (ctx) => {
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", user.userId)).unique();
      await ctx.db.patch(profile!._id, { profile_photo_asset_id: up.assetId });
    });
    expect(await user.as.mutation(api.media.mark_media_for_deletion, { p_media_asset_id: up.assetId })).toBe(false);
    expect((await asset(t, up.assetId))?.storage_delete_status).toBe("none");
  });

  test("does not touch couple media", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    expect(await couple.first.as.mutation(api.media.mark_media_for_deletion, { p_media_asset_id: up.assetId })).toBe(false);
  });
});

describe("storage cleanup", () => {
  const blobExists = (t: TestConvex, storageId: string) =>
    t.run(async (ctx) => (await ctx.db.system.get(storageId as never)) !== null);

  async function queueForDelete(t: TestConvex, assetId: string, patch: Record<string, unknown> = {}) {
    await t.run(async (ctx) => {
      const found = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique();
      await ctx.db.patch(found!._id, {
        storage_delete_status: "pending",
        deleted_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
        ...patch,
      } as never);
    });
  }

  test("deletes the blob of a queued asset and marks it deleted", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await queueForDelete(t, up.assetId);
    const result = await t.mutation(internal.media.cleanup_media_storage, {});
    expect(result).toEqual({ expired: 0, claimed: 1, deleted: 1, failed: 0, removed: 0 });
    expect(await blobExists(t, up.storageId)).toBe(false);
    const stored = await asset(t, up.assetId);
    expect(stored).toMatchObject({ storage_delete_status: "deleted", storage_delete_attempts: 1 });
    const timestamp = await transactionClock(t);
    expect(stored?.storage_deleted_at).toBe(timestamp("2026-10-10T12:00:00.000Z"));
    expect(stored?.storage_id).toBeUndefined();
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ claimed: 0 });
  });

  test("keeps the blob while a live row still references the asset", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await createMemory(couple, [up.assetId], "Kept");
    await queueForDelete(t, up.assetId);
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ claimed: 0, deleted: 0 });
    expect(await blobExists(t, up.storageId)).toBe(true);
    // It leaves the queue, and deleting the memory queues it again.
    expect((await asset(t, up.assetId))?.storage_delete_status).toBe("failed");
  });

  test("a retrying asset waits 15 minutes and a spent asset is skipped", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const waiting = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const spent = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await queueForDelete(t, waiting.assetId, { storage_delete_status: "retrying", storage_delete_attempts: 1 });
    await queueForDelete(t, spent.assetId, { storage_delete_status: "retrying", storage_delete_attempts: 5, updated_at: "2026-10-10T10:00:00.000Z" });

    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ claimed: 0 });
    vi.setSystemTime(new Date("2026-10-10T12:15:01.000Z"));
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ claimed: 1, deleted: 1 });
    expect((await asset(t, waiting.assetId))?.storage_delete_status).toBe("deleted");
    // The spent asset leaves the queue instead of being read again on every run.
    expect((await asset(t, spent.assetId))?.storage_delete_status).toBe("failed");
    expect(await blobExists(t, spent.storageId)).toBe(true);
  });

  test("a failed asset gets a new round of tries 6 hours later", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await queueForDelete(t, up.assetId, { storage_delete_status: "retrying", storage_delete_attempts: 5, updated_at: "2026-10-10T10:00:00.000Z" });
    await t.mutation(internal.media.cleanup_media_storage, {});
    expect((await asset(t, up.assetId))?.storage_delete_status).toBe("failed");

    vi.setSystemTime(new Date("2026-10-10T17:59:00.000Z"));
    expect(await t.mutation(internal.media.sweep_orphan_storage, {})).toMatchObject({ queued: 0 });
    vi.setSystemTime(new Date("2026-10-10T18:01:00.000Z"));
    expect(await t.mutation(internal.media.sweep_orphan_storage, {})).toMatchObject({ queued: 1 });
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ claimed: 1, deleted: 1 });
    expect(await asset(t, up.assetId)).toMatchObject({ storage_delete_status: "deleted", storage_delete_attempts: 1 });
    expect(await blobExists(t, up.storageId)).toBe(false);
  });

  test("expires reservations that were never uploaded", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const [row] = await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ expired: 0 });
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ expired: 1 });
    expect(await asset(t, row.media_asset_id)).toMatchObject({
      upload_status: "expired",
      storage_delete_status: "deleted",
      deleted_at: "2026-10-10T13:00:01.000Z",
    });
  });

  test("the orphan sweep queues unreferenced assets and removes unreferenced blobs", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const orphanAsset = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const rejected = await storeBlob(t, new TextEncoder().encode("rejected"), "image/jpeg");
    const recent = await storeBlob(t, new TextEncoder().encode("recent"), "image/jpeg");
    vi.setSystemTime(new Date("2026-10-11T14:00:00.000Z"));
    const fresh = await storeBlob(t, new TextEncoder().encode("fresh"), "image/jpeg");

    const result = await t.mutation(internal.media.sweep_orphan_storage, {});
    expect(result).toEqual({ queued: 0, blobs: 2 });
    expect(await blobExists(t, rejected)).toBe(false);
    expect(await blobExists(t, recent)).toBe(false);
    expect(await blobExists(t, fresh)).toBe(true);
    // A day-old upload may still be waiting for an offline write to attach it.
    expect((await asset(t, orphanAsset.assetId))?.storage_delete_status).toBe("none");
    await t.finishAllScheduledFunctions(vi.runAllTimers);

    vi.setSystemTime(new Date("2026-10-17T12:00:01.000Z"));
    expect(await t.mutation(internal.media.sweep_orphan_storage, {})).toMatchObject({ queued: 1 });
    // The finalized asset's blob is referenced, so the sweep keeps it until the asset is deleted.
    expect(await blobExists(t, orphanAsset.storageId)).toBe(true);
    expect((await asset(t, orphanAsset.assetId))?.storage_delete_status).toBe("pending");
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ deleted: 1 });
    expect(await blobExists(t, orphanAsset.storageId)).toBe(false);
  });

  test("the sweep keeps blobs that a report snapshot uses", async () => {
    const t = newTest();
    const storageId = await storeBlob(t, new TextEncoder().encode("snapshot"), "application/json");
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("report_snapshot_assets", {
        id: newUuid(),
        report_id: newUuid(),
        source_bucket: "couple-media",
        source_storage_path: "a/b.jpg",
        bucket: "report-snapshots",
        storage_path: "r/b.jpg",
        media_type: "image",
        storage_delete_status: "none",
        storage_delete_attempts: 0,
        storage_id: storageId as never,
        created_at: now,
        updated_at: now,
      });
    });
    vi.setSystemTime(new Date("2026-10-11T14:00:00.000Z"));
    expect(await t.mutation(internal.media.sweep_orphan_storage, {})).toMatchObject({ blobs: 0 });
    expect(await blobExists(t, storageId)).toBe(true);
  });

  test("one sweep reaches an orphan behind more kept blobs than fit on a page", async () => {
    const t = newTest();
    const kept = [];
    for (let index = 0; index < 2; index += 1) {
      const storageId = await storeBlob(t, new TextEncoder().encode(`kept-${index}`), "application/json");
      kept.push(storageId);
      await t.run(async (ctx) => {
        const now = new Date().toISOString();
        await ctx.db.insert("report_snapshot_assets", {
          id: newUuid(),
          report_id: newUuid(),
          source_bucket: "couple-media",
          source_storage_path: `a/${index}.jpg`,
          bucket: "report-snapshots",
          storage_path: `r/${index}.jpg`,
          media_type: "image",
          storage_delete_status: "none",
          storage_delete_attempts: 0,
          storage_id: storageId as never,
          created_at: now,
          updated_at: now,
        });
      });
      vi.advanceTimersByTime(1000);
    }
    const orphan = await storeBlob(t, new TextEncoder().encode("orphan"), "image/jpeg");

    vi.setSystemTime(new Date("2026-10-11T14:00:00.000Z"));
    await t.mutation(internal.media.sweep_orphan_storage, { limit: 2 });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await blobExists(t, orphan)).toBe(false);
    for (const storageId of kept) expect(await blobExists(t, storageId)).toBe(true);
  });
});

describe("upload limits", () => {
  const profileArgs = (user: SealingUser, overrides: Record<string, unknown> = {}) =>
    sealedReservation(user, undefined, {
      p_reserved_parent_kind: "profile_photo",
      p_reserved_parent_id: user.userId,
      p_upload_purpose: "profile_photo",
      ...overrides,
    });
  const pending = (t: TestConvex) =>
    t.run(async (ctx) => (await ctx.db.query("media_assets").collect()).filter((row) => row.upload_status === "pending"));

  test("every upload URL costs a token, replays included", async () => {
    const { first: user } = await sealedCouple();
    const args = await profileArgs(user);
    for (let call = 0; call < 10; call += 1) {
      const [row] = await user.as.mutation(api.media.create_pending_media_upload, args);
      expect(row.upload_url).toMatch(/^https:\/\//);
    }
    expect(await failure(user.as.mutation(api.media.create_pending_media_upload, args))).toEqual({
      code: "53300",
      message: "too many requests: profilePhotoUpload",
    });
  });

  test("a profile photo takes no description, and a new one replaces the unfinished one before it", async () => {
    const { t, first: user } = await sealedCouple();
    const described = await profileArgs(user);
    expect(
      await failure(user.as.mutation(api.media.create_pending_media_upload, {
        ...described,
        p_accessibility_text: await user.seal("media_description", user.userId, described.p_client_operation_id, "x".repeat(900), "p"),
      })),
    ).toEqual({ code: "23514", message: "a profile photo cannot carry a description" });
    const [first] = await user.as.mutation(api.media.create_pending_media_upload, await profileArgs(user));
    const [second] = await user.as.mutation(api.media.create_pending_media_upload, await profileArgs(user));
    expect((await pending(t)).map((row) => row.id)).toEqual([second.media_asset_id]);
    expect(await asset(t, first.media_asset_id)).toBeNull();
  });

  test("a person holds at most 100 unfinished reservations", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    for (let call = 0; call < 100; call += 1) {
      await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
    }
    expect(await failure(couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple)))).toEqual({
      code: "53300",
      message: "too many requests: pendingMediaUploads",
    });
    // The partner has their own.
    await couple.second.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple, {}, couple.second));
    // Once the old ones run out, the person can reserve again.
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    await t.mutation(internal.media.cleanup_media_storage, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
  });

  test("finalize refuses a file past the day's bytes and keeps the reservation", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await reserveAndStore(couple);
    await t.run((ctx) => rateLimiter.limit(ctx, "mediaBytes", { key: couple.first.userId, count: 2 * 1024 ** 3 - 2 }));
    expect(await failure(couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize()))).toEqual({
      code: "53300",
      message: "too many requests: mediaBytes",
    });
    expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("pending");
    // The bucket refills through the day.
    vi.setSystemTime(new Date("2026-10-10T12:10:00.000Z"));
    const [finalized] = await couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize());
    expect(finalized.upload_status).toBe("finalized");
  });

  test("finalize refuses a file past the storage ceiling and keeps the reservation", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const userId = couple.first.userId;
    const up = await reserveAndStore(couple);
    const stored = () =>
      t.run(async (ctx) => (await ctx.db.query("media_storage_usage").withIndex("by_user_id", (q) => q.eq("user_id", userId)).unique())?.byte_size);
    await t.run((ctx) => ctx.db.insert("media_storage_usage", { user_id: userId, byte_size: MEDIA_STORAGE_LIMIT_BYTES - up.bytes.length + 1 }));
    expect(await failure(couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize()))).toEqual({
      code: "53300",
      message: "media storage limit reached",
    });
    expect((await asset(t, up.row.media_asset_id))?.upload_status).toBe("pending");
    // Once the person has deleted something, the same finalize goes through.
    await t.run(async (ctx) => {
      const usage = await ctx.db.query("media_storage_usage").withIndex("by_user_id", (q) => q.eq("user_id", userId)).unique();
      await ctx.db.patch(usage!._id, { byte_size: MEDIA_STORAGE_LIMIT_BYTES - up.bytes.length });
    });
    const [finalized] = await couple.first.as.mutation(api.media.finalize_media_upload, await up.finalize());
    expect(finalized.upload_status).toBe("finalized");
    expect(await stored()).toBe(MEDIA_STORAGE_LIMIT_BYTES);
  });

  test("a profile photo is refused past what the app sends for one", async () => {
    const { t, first: user } = await sealedCouple();
    const profilePhoto = (bytes: number) =>
      uploadAsset(t, user, {
        kind: "profile_photo",
        purpose: "profile_photo",
        mediaType: "image",
        extension: "jpg",
        mime: "image/jpeg",
        parentId: user.userId,
        bytes: new Uint8Array(bytes),
      });
    // The file is sealed: 40 bytes of header and 16 of tag for each of its two 1 MiB segments come on top.
    expect(await failure(profilePhoto(1_500_000 + 40 + 32 + 1))).toEqual({ code: "23514", message: "byte size is out of range" });
    await profilePhoto(1_500_000 + 40 + 32);
  });

  test("a signed link takes from its own budget", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await createMemory(couple, [up.assetId]);
    await drainRateLimit(t, "mediaLink", couple.first.userId);
    expect(
      await failure(couple.first.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId, p_expires_in_seconds: 600 })),
    ).toEqual({ code: "53300", message: "too many requests: mediaLink" });
  });

  test("a link to a large video costs no more than ten tokens", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await createMemory(couple, [up.assetId]);
    await t.run(async (ctx) => {
      const row = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", up.assetId)).unique();
      await ctx.db.patch(row!._id, { byte_size: 80 * 1024 ** 2 });
    });
    // Empty, then two minutes of refill: 1800 an hour over 10 shards puts 6 in each of the two
    // shards a call picks, so 12 in all, far below the 80 MiB the video has.
    await drainRateLimit(t, "mediaLink", couple.first.userId);
    vi.setSystemTime(Date.now() + 2 * 60_000);
    const [link] = await couple.first.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId, p_expires_in_seconds: 600 });
    expect(link.signed_url).toContain("/media?asset=");
  });

  test("a person past the day's bytes gets no upload URL until bytes come back", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    await t.run((ctx) => rateLimiter.limit(ctx, "mediaBytes", { key: couple.first.userId, count: 2 * 1024 ** 3 }));
    const uploadBudget = () => t.run(async (ctx) => await rateLimitValue(ctx, "mediaUpload", couple.first.userId));
    const budgetBefore = await uploadBudget();
    const args = await reserveArgs(couple);
    expect(await failure(couple.first.as.mutation(api.media.create_pending_media_upload, args))).toEqual({
      code: "53300",
      message: "too many requests: mediaBytes",
    });
    expect(await pending(t)).toEqual([]);
    expect(await uploadBudget()).toBe(budgetBefore);
    vi.setSystemTime(new Date("2026-10-10T12:10:00.000Z"));
    const [row] = await couple.first.as.mutation(api.media.create_pending_media_upload, args);
    expect(row.upload_url).toMatch(/^https:\/\//);
  });
});

describe("cleanup limits", () => {
  const sweep = (t: TestConvex, limit?: number) => t.mutation(internal.media.sweep_orphan_storage, limit ? { limit } : {});
  const profilePhoto = (t: TestConvex, user: TestUser) =>
    uploadAsset(t, user, { kind: "profile_photo", purpose: "profile_photo", mediaType: "image", extension: "jpg", mime: "image/jpeg", parentId: user.userId });

  test("an unused profile photo goes after a day, and its row goes with its file", async () => {
    const { t, first: user } = await sealedCouple();
    const up = await profilePhoto(t, user);
    vi.setSystemTime(new Date("2026-10-11T11:00:00.000Z"));
    expect(await sweep(t)).toMatchObject({ queued: 0 });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    vi.setSystemTime(new Date("2026-10-11T12:00:01.000Z"));
    expect(await sweep(t)).toMatchObject({ queued: 1 });
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ deleted: 1 });
    expect(await asset(t, up.assetId)).toBeNull();
    expect(await t.run(async (ctx) => (await ctx.db.system.get(up.storageId as never)) === null)).toBe(true);
  });

  test("a stored file counts toward its owner's storage until its file is deleted", async () => {
    const { t, first: user } = await sealedCouple();
    const stored = () =>
      t.run(async (ctx) => (await ctx.db.query("media_storage_usage").withIndex("by_user_id", (q) => q.eq("user_id", user.userId)).unique())?.byte_size);
    const first = await profilePhoto(t, user);
    const second = await profilePhoto(t, user);
    expect(await stored()).toBe(first.bytes.length + second.bytes.length);
    vi.setSystemTime(new Date("2026-10-11T12:00:01.000Z"));
    await sweep(t);
    await t.mutation(internal.media.cleanup_media_storage, {});
    expect(await stored()).toBeNull();
  });

  test("the backup list keeps a profile photo only while a profile shows it", async () => {
    const { t, first: user } = await sealedCouple();
    const shown = await profilePhoto(t, user);
    await profilePhoto(t, user);
    const listed = async () =>
      (await t.query(internal.backup.list_stored_files, { paginationOpts: { numItems: 10, cursor: null } })).page.map(
        (file: { _id: string }) => file._id,
      );
    expect(await listed()).toEqual([]);
    await user.as.mutation(api.identity.complete_profile_onboarding, { p_time_zone_id: "Europe/Oslo", p_profile_photo_asset_id: shown.assetId });
    expect(await listed()).toEqual([shown.storageId]);
  });

  test("reservations whose file is already gone do not hold up expiry for everyone else", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const rows: { media_asset_id: string }[] = [];
    for (let call = 0; call < 3; call += 1) {
      const [row] = await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
      rows.push(row);
    }
    // An account deletion queued and deleted the first two before they ran out.
    await t.run(async (ctx) => {
      for (const row of rows.slice(0, 2)) {
        const found = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", row.media_asset_id)).unique();
        await ctx.db.patch(found!._id, { storage_delete_status: "deleted", deleted_at: new Date().toISOString() });
      }
    });
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    await t.mutation(internal.media.cleanup_media_storage, { limit: 2 });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    for (const row of rows) expect((await asset(t, row.media_asset_id))?.upload_status).toBe("expired");
  });

  test("a reservation that expired a month ago is deleted", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const [row] = await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    await t.mutation(internal.media.cleanup_media_storage, {});
    vi.setSystemTime(new Date("2026-11-09T12:00:00.000Z"));
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ removed: 0 });
    vi.setSystemTime(new Date("2026-11-10T13:00:02.000Z"));
    expect(await t.mutation(internal.media.cleanup_media_storage, {})).toMatchObject({ removed: 1 });
    expect(await asset(t, row.media_asset_id)).toBeNull();
  });

  test("a sweep does not start while the last one still runs", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const first = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const second = await uploadAsset(t, couple.first, photo(couple.coupleId));
    vi.setSystemTime(new Date("2026-10-18T12:00:00.000Z"));
    expect(await sweep(t, 1)).toMatchObject({ queued: 1 });
    // The next cron run comes while the first sweep's next page waits.
    expect(await sweep(t, 1)).toEqual({ queued: 0, blobs: 0 });
    expect((await asset(t, second.assetId))?.storage_delete_status).toBe("none");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await asset(t, first.assetId))?.storage_delete_status).toBe("pending");
    expect((await asset(t, second.assetId))?.storage_delete_status).toBe("pending");
    // Once it finished, the next one starts.
    const third = await uploadAsset(t, couple.first, photo(couple.coupleId));
    vi.setSystemTime(new Date("2026-10-26T12:00:00.000Z"));
    await sweep(t);
    expect((await asset(t, third.assetId))?.storage_delete_status).toBe("pending");
  });

  const pendingJobs = (t: TestConvex, name: string) =>
    t.run(async (ctx) =>
      (await ctx.db.system.query("_scheduled_functions").collect()).filter((job) => job.name.endsWith(name) && job.state.kind === "pending"),
    );

  test("a sweep whose next page never ran does not hold up the next one", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const first = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const second = await uploadAsset(t, couple.first, photo(couple.coupleId));
    vi.setSystemTime(new Date("2026-10-18T12:00:00.000Z"));
    expect(await sweep(t, 1)).toMatchObject({ queued: 1 });
    // The next page fails or is lost, as when the server restarts.
    await t.run(async (ctx) => {
      for (const job of await ctx.db.system.query("_scheduled_functions").collect()) {
        if (job.state.kind === "pending") await ctx.scheduler.cancel(job._id);
      }
    });
    expect(await sweep(t, 1)).toMatchObject({ queued: 1 });
    expect((await asset(t, first.assetId))?.storage_delete_status).toBe("pending");
    expect((await asset(t, second.assetId))?.storage_delete_status).toBe("pending");
  });

  test("the five minute cleanup does not start a second expiry run beside one that still goes", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    for (let call = 0; call < 4; call += 1) {
      await couple.first.as.mutation(api.media.create_pending_media_upload, await reserveArgs(couple));
    }
    vi.setSystemTime(new Date("2026-10-10T13:00:01.000Z"));
    await t.mutation(internal.media.cleanup_media_storage, { limit: 1 });
    await t.mutation(internal.media.cleanup_media_storage, { limit: 1 });
    expect(await pendingJobs(t, "expire_pending_uploads")).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await pendingJobs(t, "expire_pending_uploads")).toHaveLength(0);
  });

  test("the backup list leaves out files nothing holds", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const kept = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await storeBlob(t, new TextEncoder().encode("never finalized"), "image/jpeg");
    const listed = await t.query(internal.backup.list_stored_files, { paginationOpts: { numItems: 10, cursor: null } });
    expect(listed.page.map((file: { _id: string }) => file._id)).toEqual([kept.storageId]);
    expect(listed.isDone).toBe(true);
  });
});
