import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { encryptedPair } from "./encryption.testHelpers";
import { hmacSha256Hex, sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { makeAsset, makeChatMessage, makeDailyAnswer, operation } from "./reports.fixtures";
import { createSignedInUser, type TestConvex, type TestCouple } from "./test.setup";

// Synthetic canaries only. A marker that turns up in a stored row the reporter never selected is a leak.
const SECRET = "canary-unselected-7f3a";
const DISCLOSED = "canary-disclosed-2b91";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

async function setup() {
  const pair = await encryptedPair();
  const couple: TestCouple = { coupleId: pair.coupleId, pairId: pair.pairId, first: pair.alice, second: pair.bob };
  return { ...pair, couple };
}

type Setup = Awaited<ReturnType<typeof setup>>;

/** A sealed chat message from Alice with one sealed photo. */
async function sealedMessage(s: Setup, text = SECRET) {
  const photo = await makeAsset(s.t, s.couple, {
    bytes: `ciphertext ${SECRET}`,
    path: `${s.coupleId}/image/${newUuid()}.bin`,
  });
  const { id } = await makeChatMessage(s.t, s.couple, [photo.id]);
  const revision = newUuid();
  const sealedBody = await s.alice.seal("thread_body", id, revision, text);
  await s.t.run(async (ctx) => {
    const row = (await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", id)).unique())!;
    await ctx.db.patch(row._id, { sealed_body: sealedBody, body_revision: revision });
  });
  return { id, revision, photo, sealedBody };
}

/** Independent WebCrypto producer. Only a new attachment ciphertext reaches temporary storage. */
async function upload(s: Setup, message: Awaited<ReturnType<typeof sealedMessage>>, op: string, text: string) {
  const bytes = new TextEncoder().encode(text);
  const mime = "image/jpeg";
  const sha256 = await sha256Hex(bytes);
  const aad = ["report-file1", s.bob.userId, "thread_message", message.id, "-", op, message.revision,
    message.photo.id, mime, bytes.length, sha256].join(".");
  const key = crypto.getRandomValues(new Uint8Array(32));
  const opening = btoa(String.fromCharCode(...key));
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const cipher = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv: nonce, additionalData: new TextEncoder().encode(aad) },
    await crypto.subtle.importKey("raw", key, "AES-GCM", false, ["encrypt"]), bytes,
  );
  const sealed = new Uint8Array([...nonce, ...new Uint8Array(cipher)]);
  const hash = await sha256Hex(sealed);
  const type = "application/vnd.paeonia.report1." + await hmacSha256Hex(opening, aad + "." + hash);
  const storageId = await s.t.run((ctx) => ctx.storage.store(new Blob([sealed], { type })));
  return {
    storage_id: storageId as string, byte_size: bytes.length, sha256, mime_type: mime,
    opening, ciphertext_sha256: hash, revision: message.revision,
  };
}

function args(targetId: string, overrides: Record<string, unknown> = {}) {
  return {
    p_reason: "harassment",
    p_note: null,
    p_target_kind: "thread_message",
    p_target_id: targetId,
    p_target_aux_id: null,
    p_block_reported_user: false,
    ...operation(),
    ...overrides,
  };
}

async function stored(t: TestConvex) {
  return await t.run(async (ctx) => ({
    snapshots: await ctx.db.query("report_snapshots").collect(),
    assets: await ctx.db.query("report_snapshot_assets").collect(),
    operations: await ctx.db.query("client_operations").collect(),
  }));
}

describe("an enrolled reporter", () => {
  test("selected evidence on a repeated target gets a new ticket, and exact retries return only that ticket", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const submit = (payload: ReturnType<typeof args>) => s.bob.as.mutation(api.reports.submit_leave_and_report, payload);
    const first = await submit(args(message.id));
    const op = operation(2);
    const file = await upload(s, message, op.p_client_operation_id, DISCLOSED);
    const selected = { kind: "file", source_media_asset_id: message.photo.id, ...file };
    const text = { kind: "text", field: "body", text: "yes", revision: message.revision };
    const request = (items: unknown[]) => args(message.id, { ...op, p_disclosure_version: 1, p_evidence: items });
    const second = await submit(request([text, selected]));
    expect(second).not.toBe(first);
    expect(await submit(request([text, selected]))).toBe(second);
    await expect(submit(request([{ ...text, text: "no" }, selected]))).rejects.toThrow(/23505/);
    await expect(submit(request([text]))).rejects.toThrow(/23505/);
    await expect(submit(request([text, { ...selected, storage_id: "substitute" }]))).rejects.toThrow(/23505/);
    await expect(submit(request([text, { ...selected, opening: btoa("x".repeat(32)) }]))).rejects.toThrow(/23505/);
    await expect(submit(request([text, { ...selected, sha256: "0".repeat(64) }]))).rejects.toThrow(/23505/);
    await expect(submit(args(message.id, op))).rejects.toThrow(/23505/);
    await expect(submit(args(message.id, { p_disclosure_version: 1, p_evidence: [selected] }))).rejects.toThrow(/42501/);
    const withNote = await submit(args(message.id, { p_note: "More context" }));
    expect([first, second]).not.toContain(withNote);
    expect(await submit(args(message.id, { p_note: "More context" }))).toBe(withNote);
    const state = await stored(s.t);
    expect(state.snapshots).toHaveLength(3);
    expect(state.assets.map((asset) => asset.report_id)).toEqual([second]);
    const snapshot = (id: string) => state.snapshots.find((row) => row.report_id === id)!.snapshot;
    expect(snapshot(first).reporter_evidence).toBeUndefined();
    expect(snapshot(second).reporter_evidence.texts[0].text).toBe("yes");
    expect(snapshot(withNote).note).toBe("More context");
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the receipt cannot identify a short disclosure, even when receipt cleanup lags past retention", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const request = (text: string) => args(message.id, {
      p_disclosure_version: 1,
      p_evidence: [{ kind: "text", field: "body", text, revision: message.revision }],
    });
    const first = request("A");
    const second = request("B");
    for (const payload of [first, second]) {
      const id = await s.bob.as.mutation(api.reports.submit_leave_and_report, payload);
      await s.t.mutation(internal.moderation.apply_report_moderation_action, {
        p_report_id: id, p_action_kind: "dismiss", p_operator_identifier: "ops@example.test",
      });
    }
    const issued = await stored(s.t);
    const tickets = issued.operations.filter((row) => row.operation_kind === "submit_content_report");
    expect(tickets).toHaveLength(2);
    expect(tickets[0].request_hash).toBe(tickets[1].request_hash);
    expect(issued.snapshots.map((row) => row.snapshot.reporter_evidence.texts[0].text)).toEqual(["A", "B"]);
    const actions = await s.t.run((ctx) => ctx.db.query("moderation_actions").collect());
    const deadlines = issued.snapshots.map((row) => {
      const start = actions.find((action) => action.report_id === row.report_id)!.created_at;
      expect(Date.parse(row.delete_after!) - Date.parse(start)).toBe(180 * 86_400_000);
      return Date.parse(row.delete_after!);
    });
    await s.t.mutation(internal.moderation.purge_deleted_report_snapshots, {
      p_now: new Date(Math.min(...deadlines) - 1).toISOString(),
    });
    expect((await stored(s.t)).snapshots).toHaveLength(2);
    vi.setSystemTime(Math.max(...deadlines) + 1);
    await expect(s.bob.as.mutation(api.reports.submit_leave_and_report, first)).rejects.toThrow(/23505/);
    await s.t.mutation(internal.moderation.purge_deleted_report_snapshots, {});
    expect((await stored(s.t)).snapshots).toHaveLength(0);
    await expect(s.bob.as.mutation(api.reports.submit_leave_and_report, second)).rejects.toThrow(/23505/);
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a loose ciphertext can only be attached to its intended submission, and abandoned files are swept", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const op = operation();
    const file = await upload(s, message, op.p_client_operation_id, DISCLOSED);
    const submit = (change: Record<string, unknown> = {}, operationFields = op) =>
      s.bob.as.mutation(api.reports.submit_leave_and_report, args(message.id, {
        ...operationFields, p_disclosure_version: 1,
        p_evidence: [{ kind: "file", source_media_asset_id: message.photo.id, ...file, ...change }],
      }));
    await expect(submit({}, operation())).rejects.toThrow(/42501.*not bound/);
    await expect(submit({ sha256: "0".repeat(64) })).rejects.toThrow(/42501.*not bound/);
    await expect(submit({ opening: btoa("x".repeat(32)) })).rejects.toThrow(/42501.*not bound/);
    await expect(submit({ mime_type: "image/png" })).rejects.toThrow(/42501.*not bound/);
    await expect(submit({ opening: "" })).rejects.toThrow(/23514.*opening/);
    await expect(submit({ opening: btoa("x".repeat(31)) })).rejects.toThrow(/23514.*opening/);
    await expect(submit({ opening: "A".repeat(42) + "B=" })).rejects.toThrow(/23514.*opening/);
    await expect(submit({ byte_size: file.byte_size + 1 })).rejects.toThrow(/23514.*size/);
    await expect(submit({ revision: newUuid() })).rejects.toThrow(/40001/);
    const read = () => s.t.run(async (ctx) => {
      const blob = await ctx.storage.get(file.storage_id as Id<"_storage">);
      return blob ? { text: await blob.text(), type: blob.type } : null;
    });
    const raw = await read();
    expect(raw!.text).not.toContain(DISCLOSED);
    expect(raw!.type).not.toContain(file.opening);
    expect(raw!.type).not.toContain(file.sha256);
    const state = await stored(s.t);
    expect(state.assets).toHaveLength(0);
    expect(state.snapshots).toHaveLength(0);
    expect(JSON.stringify(state)).not.toContain(file.opening);
    vi.setSystemTime(new Date("2026-10-10T16:00:00.000Z"));
    await s.t.mutation(internal.media.sweep_orphan_storage, {});
    expect(await read()).toBeNull();
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an unenrolled former partner does not trigger a legacy automatic copy", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const photo = await makeAsset(s.t, s.couple, { bytes: "legacy-or-mixed", path: newUuid() + ".jpg" });
    await s.t.run(async (ctx) => {
      const account = await ctx.db.query("encryption_accounts").withIndex("by_user_current",
        (q) => q.eq("user_id", s.bob.userId)).unique();
      await ctx.db.delete(account!._id);
    });
    await s.bob.as.mutation(api.reports.submit_leave_and_report, args(message.id));
    await s.bob.as.mutation(api.reports.submit_leave_and_report, args(photo.id, { p_target_kind: "media_asset" }));
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
    const state = await stored(s.t);
    expect(state.snapshots).toHaveLength(2);
    expect(state.snapshots[1].snapshot.target.storage_path).toBeUndefined();
    expect(state.assets).toHaveLength(0);
  });

  test("keeps no copy of sealed content they did not select", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    await s.bob.as.mutation(api.reports.submit_leave_and_report, args(message.id));

    const state = await stored(s.t);
    expect(state.assets).toEqual([]);
    const target = state.snapshots[0].snapshot.target;
    expect(target).toEqual({
      target_kind: "thread_message",
      message_id: message.id,
      thread_id: expect.any(String),
      sender_user_id: s.alice.userId,
      body_revision: message.revision,
      moderation_status: "visible",
      media_asset_ids: [message.photo.id],
    });
    expect(state.snapshots[0].snapshot.reporter_evidence).toBeUndefined();
    expect(JSON.stringify(state)).not.toContain("p1.");
    expect(JSON.stringify(state)).not.toContain(SECRET);
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await s.t.run((ctx) => ctx.db.query("report_snapshot_assets").collect())).toEqual([]);
  });

  test("a file of a deleted chat cannot be reported before its cleanup page runs", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    await s.t.run(async (ctx) => {
      const asset = (await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", message.photo.id)).unique())!;
      await ctx.db.patch(asset._id, {
        reserved_parent_kind: "thread_message_media", reserved_parent_id: message.id, upload_purpose: "thread_media",
      });
    });
    const target = { p_target_kind: "media_asset", p_target_id: message.photo.id };
    const source = () => s.bob.as.query(api.reports.get_report_evidence_source, target);
    expect((await source())?.files).toHaveLength(1);
    await s.t.run(async (ctx) => {
      const row = (await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", message.id)).unique())!;
      const thread = (await ctx.db.query("conversation_threads").withIndex("by_uuid", (q) => q.eq("id", row.thread_id)).unique())!;
      await ctx.db.patch(thread._id, { deleted_at: "2026-10-10T12:00:00.000Z" });
    });
    expect(await source()).toBeNull();
    await expect(s.bob.as.mutation(api.reports.create_report_evidence_upload, {
      ...target, p_source_media_asset_id: message.photo.id,
    })).rejects.toThrow(/22023/);
  });

  test("previews the sealed target and stores only the selected evidence, marked as theirs", async () => {
    const s = await setup();
    const message = await sealedMessage(s, DISCLOSED);
    const source = await s.bob.as.query(api.reports.get_report_evidence_source, {
      p_target_kind: "thread_message",
      p_target_id: message.id,
    });
    expect(source).toEqual({
      target_kind: "thread_message",
      reported_user_id: s.alice.userId,
      revision: message.revision,
      texts: [{ field: "body", value: message.sealedBody, object: message.id }],
      files: [{ media_asset_id: message.photo.id, media_type: "image", upload_purpose: "memory_photo" }],
    });

    const { upload_url } = await s.bob.as.mutation(api.reports.create_report_evidence_upload, {
      p_target_kind: "thread_message",
      p_target_id: message.id,
      p_source_media_asset_id: message.photo.id,
    });
    expect(upload_url).toEqual(expect.any(String));
    const submission = operation();
    const file = await upload(s, message, submission.p_client_operation_id, `readable ${DISCLOSED}`);
    const reportId = await s.bob.as.mutation(
      api.reports.submit_leave_and_report,
      args(message.id, {
        ...submission,
        p_disclosure_version: 1,
        p_evidence: [
          { kind: "text", field: "body", text: DISCLOSED, revision: message.revision.toUpperCase() },
          { kind: "file", source_media_asset_id: message.photo.id, ...file },
        ],
      }),
    );

    const state = await stored(s.t);
    expect(state.snapshots[0].snapshot.reporter_evidence).toEqual({
      source: "reporter_provided",
      independently_verified: false,
      disclosure_version: 1,
      disclosed_at: expect.any(String),
      client_operation_id: submission.p_client_operation_id,
      target_id: message.id,
      target_aux_id: null,
      texts: [{ field: "body", text: DISCLOSED, target_revision: message.revision }],
      files: [{
        snapshot_asset_id: state.assets[0].id,
        source_media_asset_id: message.photo.id,
        media_type: "image",
        mime_type: "image/jpeg",
        byte_size: file.byte_size,
        sha256: file.sha256,
        ciphertext_sha256: file.ciphertext_sha256,
        opening: file.opening,
        target_revision: file.revision,
      }],
    });
    expect(state.assets).toHaveLength(1);
    expect(state.assets[0]).toMatchObject({
      report_id: reportId,
      source_media_asset_id: message.photo.id,
      bucket: "report-snapshots",
      storage_path: `${reportId}/${state.assets[0].id}.bin`,
      storage_id: file.storage_id,
      provenance: "reporter_disclosed",
      sha256: file.ciphertext_sha256,
      byte_size: file.byte_size + 28,
    });
    for (const value of [DISCLOSED, file.sha256, file.opening, file.ciphertext_sha256, file.storage_id]) {
      expect(JSON.stringify(state.operations)).not.toContain(value);
    }
    // The sealed photo stays the partner's own file.
    const photo = await s.t.run((ctx) => ctx.db.system.get(message.photo.storageId));
    expect(photo).not.toBeNull();
  });

  test("refuses evidence the reporter did not consent to, could not read, or that is not readable", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const text = (overrides: Record<string, unknown>) => ({
      kind: "text", field: "body", text: DISCLOSED, revision: message.revision, ...overrides,
    });
    const submit = (evidence: unknown[], extra: Record<string, unknown> = { p_disclosure_version: 1 }) =>
      s.bob.as.mutation(api.reports.submit_leave_and_report, args(message.id, { p_evidence: evidence, ...extra }));

    await expect(submit([text({})], {})).rejects.toThrow(/23514.*consent/);
    await expect(submit([text({ field: "title" })])).rejects.toThrow(/23514.*field is not supported/);
    await expect(submit([text({ text: message.sealedBody })])).rejects.toThrow(/23514.*not readable/);
    await expect(submit([text({ text: "  " + message.sealedBody.replace("p1.s.", "p1.is.") })])).rejects.toThrow(/23514.*not readable/);
    await expect(submit([text({}), text({})])).rejects.toThrow(/23514.*repeats a field/);
    // An edit since the preview: the phone loads the target again.
    await expect(submit([text({ revision: newUuid() })])).rejects.toThrow(/40001.*out of date/);

    // The partner's sealed file, known from a signed link, cannot be passed off as an upload.
    const file = await upload(s, message, newUuid(), "readable");
    const selected = { kind: "file", source_media_asset_id: message.photo.id, ...file };
    await expect(submit([
      selected, { ...selected, storage_id: "other", source_media_asset_id: newUuid() },
    ])).rejects.toThrow(/23514.*repeats a file/);
    const theirs = { ...file, storage_id: message.photo.storageId, byte_size: message.photo.size, sha256: message.photo.sha };
    await expect(submit([{ kind: "file", source_media_asset_id: message.photo.id, ...theirs }])).rejects.toThrow(/42501/);
    // A file that is not part of the reported message.
    const other = await makeAsset(s.t, s.couple, { path: `${s.coupleId}/image/${newUuid()}.bin` });
    await expect(submit([{ kind: "file", source_media_asset_id: other.id, ...file }])).rejects.toThrow(/42501.*not part/);
    // Bytes that are not what the phone described.
    await expect(
      submit([{ kind: "file", source_media_asset_id: message.photo.id, ...file, ciphertext_sha256: "0".repeat(64) }]),
    ).rejects.toThrow(/23514.*sha256/);
    await expect(
      submit([{ kind: "file", source_media_asset_id: message.photo.id, ...file, mime_type: "application/pdf" }]),
    ).rejects.toThrow(/23514.*mime/);
    // A loose blob from hours ago is someone else's upload.
    vi.setSystemTime(new Date("2026-10-10T19:00:00.000Z"));
    await expect(submit([{ kind: "file", source_media_asset_id: message.photo.id, ...file }])).rejects.toThrow(/42501/);

    expect((await stored(s.t)).snapshots).toEqual([]);
  });

  test("someone who left can still report a message, but gets none of its sealed content", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const source = () => s.bob.as.query(api.reports.get_report_evidence_source, {
      p_target_kind: "thread_message", p_target_id: message.id,
    });
    expect((await source())?.texts).toHaveLength(1);
    await s.bob.as.mutation(api.relationship.leave_relationship, operation(2));
    expect(await source()).toBeNull();
    expect(await s.bob.as.mutation(api.reports.submit_leave_and_report, args(message.id, operation(3)))).toEqual(expect.any(String));
  });

  test("cannot preview or upload for content they may not read", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    // Alice cannot report herself.
    expect(await s.alice.as.query(api.reports.get_report_evidence_source, {
      p_target_kind: "thread_message", p_target_id: message.id,
    })).toBeNull();
    // Someone outside the relationship.
    const stranger = await createSignedInUser(s.t);
    expect(await stranger.as.query(api.reports.get_report_evidence_source, {
      p_target_kind: "thread_message", p_target_id: message.id,
    })).toBeNull();
    await expect(stranger.as.mutation(api.reports.create_report_evidence_upload, {
      p_target_kind: "thread_message", p_target_id: message.id, p_source_media_asset_id: message.photo.id,
    })).rejects.toThrow(/22023|42501/);
    // Bob's own photo is no evidence against Alice.
    const own = await makeAsset(s.t, s.couple, { ownerUserId: s.bob.userId, path: `${s.coupleId}/image/${newUuid()}.bin` });
    await expect(s.bob.as.mutation(api.reports.create_report_evidence_upload, {
      p_target_kind: "thread_message", p_target_id: message.id, p_source_media_asset_id: own.id,
    })).rejects.toThrow(/42501.*not part/);
  });

  test("sees a partner's daily answer only after answering, and a letter only once opened", async () => {
    const s = await setup();
    const answer = await makeDailyAnswer(s.t, s.couple, []);
    const revision = newUuid();
    const answerRow = await s.t.run(async (ctx) =>
      (await ctx.db.query("daily_question_answers").withIndex("by_uuid", (q) => q.eq("id", answer.id)).unique())!,
    );
    const sealedText = await s.alice.seal("daily_text", `${answer.id}:${answerRow.instance_id}`, revision, SECRET, "g");
    await s.t.run(async (ctx) => {
      await ctx.db.patch(answerRow._id, { sealed_text: sealedText, answer_revision: revision });
      // Bob has not answered yet.
      const bobs = await ctx.db.query("daily_question_answers")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", answerRow.instance_id).eq("user_id", s.bob.userId))
        .unique();
      await ctx.db.delete(bobs!._id);
    });
    const dailySource = () => s.bob.as.query(api.reports.get_report_evidence_source, {
      p_target_kind: "daily_answer", p_target_id: answer.id,
    });
    expect(await dailySource()).toBeNull();
    await s.t.run((ctx) => ctx.db.insert("daily_question_answers", {
      id: newUuid(), instance_id: answerRow.instance_id, user_id: s.bob.userId, moderation_status: "visible",
      created_at: answerRow.created_at, updated_at: answerRow.created_at,
    }));
    expect(await dailySource()).toMatchObject({
      revision,
      texts: [{ field: "text", value: sealedText, object: `${answer.id}:${answerRow.instance_id}` }],
    });

    const letterId = newUuid();
    const contentRevision = newUuid();
    const body = await s.alice.seal("letter_body", letterId, contentRevision, SECRET, "g");
    const template = await s.alice.seal("letter_template", letterId, contentRevision, "blank           ", "g");
    const now = new Date().toISOString();
    const letterDoc = await s.t.run((ctx) => ctx.db.insert("letters", {
      id: letterId, couple_id: s.coupleId, author_user_id: s.alice.userId, recipient_user_id: s.bob.userId,
      body, sealed_template: template, content_revision: contentRevision, delivery_kind: "at", deliver_at: now,
      waits_since: now, state: "delivered", delivered_at: now, moderation_status: "visible", created_at: now,
    }));
    const letterSource = () => s.bob.as.query(api.reports.get_report_evidence_source, {
      p_target_kind: "letter", p_target_id: letterId,
    });
    expect(await letterSource()).toBeNull();
    await s.t.run((ctx) => ctx.db.patch(letterDoc, { state: "opened", opened_at: now }));
    expect(await letterSource()).toMatchObject({
      revision: contentRevision,
      texts: [{ field: "body", value: body, object: letterId }],
    });

    // The report on the opened letter keeps neither the sealed body nor the template.
    await s.bob.as.mutation(api.reports.submit_leave_and_report, args(letterId, { p_target_kind: "letter" }));
    const target = (await stored(s.t)).snapshots[0].snapshot.target;
    expect(target).toEqual({
      target_kind: "letter",
      letter_id: letterId,
      author_user_id: s.alice.userId,
      content_revision: contentRevision,
      created_at: now,
      moderation_status: "visible",
      media_asset_ids: [],
    });
  });

  test("expired text, openings and readable digests disappear even when blob deletion is delayed", async () => {
    const s = await setup();
    const message = await sealedMessage(s);
    const submission = operation();
    const file = await upload(s, message, submission.p_client_operation_id, `readable ${DISCLOSED}`);
    const request = args(message.id, {
      ...submission,
      p_disclosure_version: 1,
      p_evidence: [
        { kind: "text", field: "body", text: DISCLOSED, revision: message.revision },
        { kind: "file", source_media_asset_id: message.photo.id, ...file },
      ],
    });
    const reportId = await s.bob.as.mutation(api.reports.submit_leave_and_report, request);
    // Not swept as an orphan while the report keeps it.
    vi.setSystemTime(new Date("2026-10-13T12:00:00.000Z"));
    await s.t.mutation(internal.media.sweep_orphan_storage, {});
    expect(await s.t.run((ctx) => ctx.db.system.get(file.storage_id as Id<"_storage">))).not.toBeNull();

    await s.t.mutation(internal.moderation.apply_report_moderation_action, {
      p_report_id: reportId, p_action_kind: "dismiss", p_operator_identifier: "ops@example.test",
    });
    const deadline = Date.parse((await stored(s.t)).snapshots[0].delete_after!);
    // Keep the work item for storage deletion. It has no opening or readable digest.
    vi.setSystemTime(deadline);
    await s.t.mutation(internal.moderation.purge_deleted_report_snapshots, {});
    const waiting = await stored(s.t);
    expect(waiting.snapshots).toHaveLength(0);
    expect(waiting.assets).toHaveLength(1);
    expect(waiting.assets[0].storage_id).toBe(file.storage_id);
    expect(await s.t.run((ctx) => ctx.db.system.get(file.storage_id as Id<"_storage">))).not.toBeNull();
    for (const value of [DISCLOSED, file.sha256, file.opening]) expect(JSON.stringify(waiting)).not.toContain(value);
    await expect(s.bob.as.mutation(api.reports.submit_leave_and_report, request)).rejects.toThrow(/23505/);
    await s.t.mutation(internal.moderation.delete_expired_report_snapshot_storage, {});
    expect(await s.t.run((ctx) => ctx.db.system.get(file.storage_id as Id<"_storage">))).toBeNull();
    await s.t.mutation(internal.moderation.purge_deleted_report_snapshots, {});
    const purged = await stored(s.t);
    expect(purged.assets).toEqual([]);
    expect(purged.snapshots).toEqual([]);
    for (const value of [file.sha256, file.opening, file.ciphertext_sha256, file.storage_id]) {
      expect(JSON.stringify(purged.operations)).not.toContain(value);
    }
    // The partner's sealed file is untouched.
    expect(await s.t.run((ctx) => ctx.db.system.get(message.photo.storageId))).not.toBeNull();
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
