import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { FunctionReference } from "convex/server";
import { api, internal } from "../../../backend/convex/_generated/api";
import { getByUuid } from "../../../backend/convex/lib/db";
import { encryptionAccount, requireSealed, sealedHeader } from "../../../backend/convex/lib/encryption";
import { failure, op, setMediaEnv } from "../../../backend/convex/media.testing";
import { createSignedInUser } from "../../../backend/convex/test.setup";
import { capacityProof } from "./Capacity";
import { fixture } from "./Fixture";

const queries: Record<string, FunctionReference<"query">> = {
  "encryption:directory_state": api.encryption.directory_state,
  "encryption:device_request": api.encryption.device_request,
  "encryptionHistory:released_page": api.encryptionHistory.released_page,
  "dataExportStatus:get_data_export": api.dataExportStatus.get_data_export,
  "dataExportStatus:get_export_keys": api.dataExportStatus.get_export_keys,
  "legacyImport:read_page": api.legacyImport.read_page,
  "legacyMedia:discover": api.legacyMedia.discover,
  "access:get_access_snapshot": api.access.get_access_snapshot,
  "identity:get_profile_name_share": api.identity.get_profile_name_share,
  "dailyQuestionChat:get_daily_question_chat": api.dailyQuestionChat.get_daily_question_chat,
  "memories:get_memories": api.memories.get_memories,
  "countdowns:get_countdowns": api.countdowns.get_countdowns,
  "callPlans:get_call_plans": api.callPlans.get_call_plans,
  "visits:get_visits": api.visits.get_visits,
  "firstDay:get_first_day_draft": api.firstDay.get_first_day_draft,
  "letters:get_letters": api.letters.get_letters,
  "stories:get_stories": api.stories.get_stories,
  "threads:get_thread_messages": api.threads.get_thread_messages,
  "threads:get_conversation_threads": api.threads.get_conversation_threads,
};

const mutations: Record<string, FunctionReference<"mutation">> = {
  "encryption:create_vault": api.encryption.create_vault,
  "encryption:request_device": api.encryption.request_device,
  "encryption:enroll_device": api.encryption.enroll_device,
  "encryption:restore_archives": api.encryption.restore_archives,
  "partnerNickname:set_partner_nickname": api.partnerNickname.set_partner_nickname,
  "encryption:approve_device": api.encryption.approve_device,
  "encryptionHistory:store_page": api.encryptionHistory.store_page,
  "stories:set_note": api.stories.set_note,
  "dataExport:request_data_export": api.dataExport.request_data_export,
  "dataExport:create_data_export_download_links": api.dataExport.create_data_export_download_links,
  "encryption:propose_epoch": api.encryption.propose_epoch,
  "encryption:accept_epoch": api.encryption.accept_epoch,
  "legacyImport:begin": api.legacyImport.begin,
  "legacyImport:commit_page": api.legacyImport.commit_page,
  "legacyImport:finish": api.legacyImport.finish,
  "identity:ensure_current_user": api.identity.ensure_current_user,
  "identity:share_profile_name": api.identity.share_profile_name,
  "daily:submit_daily_answer": api.daily.submit_daily_answer,
  "letters:open_letter": api.letters.open_letter,
};

type Call = {
  caller: "owner" | "partner" | "next";
  kind: "query" | "mutation";
  path: string;
  args: Record<string, unknown>;
  format: string;
};
type Frame = Call | { event: "setup" | "passed" | "close" | "assemble" | "leave" | "join" | "signOut" }
  | { event: "part"; url: string; proof: string }
  | { event: "revoke"; device: string };

test.each(["closure", "a change of partner", "a full device list"])("Swift resumes import and verifies recovery after %s", async scenario => {
  const { t, first, second, setup, note } = await fixture();
  const next = scenario === "a change of partner" ? await createSignedInUser(t) : undefined;
  const capacity = scenario === "a full device list" ? capacityProof(t, first) : null;
  const home = mkdtempSync(join(tmpdir(), "Paeonia-Import-"));
  const program = fileURLToPath(new URL("../../../.build/e2ee/import-proof/.build/debug/ImportProof", import.meta.url));
  const child = spawn(program, [], { env: { HOME: home, CFFIXED_USER_HOME: home, TMPDIR: home }, timeout: 45_000 });
  const completion = new Promise<number | null>((resolve, reject) => {
    child.once("error", reject);
    child.once("close", resolve);
  });
  let diagnostics = "";
  child.stderr.setEncoding("utf8").on("data", (chunk: string) => { diagnostics += chunk; });
  const replies = createInterface({ input: child.stdout });
  let passed = false;
  let closed = false;
  let revoked = false;
  let newCouple: string | null = null;
  let held: Call["args"] | undefined;
  let refusedNote = false;
  let refusedApproval = false;
  let lastCall = "setup";
  let started = 0;
  let ended = false;
  let denied = 0;
  let mediaPages = 0;
  let dropped = false;
  let current = "";
  const messagePages: number[] = [];
  const committed = new Set<string>();
  const imported = { p: 0, s: 0, g: 0 };

  function expectProtected(value: unknown) {
    const raw = JSON.stringify(value);
    expect([setup.marker, note, "Åse Ek", "Søtnos"].some(marker => raw.includes(marker))).toBe(false);
  }

  async function call({ caller, path, kind, args, format }: Call) {
    expect(format).toBe("json");
    lastCall = path;
    if (closed) expect(caller === "owner" && path.startsWith("dataExport")).toBe(true);
    const user = { owner: first, partner: second, next }[caller];
    if (!user) throw new Error("unexpected test identity");
    if (path === "legacyImport:read_page" && (!started || ended)) {
      await expect(user.as.query(queries[path], args)).rejects.toThrow();
      ++denied;
      return { status: "error", errorData: { code: "42501", message: "outside import" } };
    }
    if (path === "legacyImport:begin") {
      await expect(second.as.mutation(mutations[path], args)).rejects.toThrow();
      ++started;
    }
    if (kind === "query") {
      if (!Object.hasOwn(queries, path)) throw new Error("unexpected query " + path);
      if (capacity && caller === "owner" && path === "stories:get_stories") {
        return capacity.refuseRead(user.as.query(queries[path], args));
      }
      if (path === "encryption:device_request" && newCouple) {
        const errorData = await failure(user.as.query(queries[path], args));
        expect(errorData.code).toBe("42501");
        refusedApproval = true;
        return { status: "error", errorData };
      }
      const value = await user.as.query(queries[path], args);
      if (path === "dataExportStatus:get_export_keys") expect(value === null).toBe(revoked);
      if (path === "legacyImport:read_page") {
        expect(JSON.stringify(value).includes(note)).toBe(false);
        current = value.source;
        if (current === "thread_messages") messagePages.push(value.fields.length);
      } else if (path === "legacyMedia:discover") {
        ++mediaPages;
        expect(value.items).toEqual([]);
      } else if (ended) {
        expectProtected(value);
        if (path === "dailyQuestionChat:get_daily_question_chat" && caller === "partner") {
          const imported = value.answer_details.find((row: { answer_id: string }) => row.answer_id === setup.answer);
          if (imported?.can_view_answer === false) expect(JSON.stringify(value).includes("p1.ig.")).toBe(false);
        }
      }
      return { status: "success", value };
    }
    if (!Object.hasOwn(mutations, path)) throw new Error("unexpected mutation " + path);
    expectProtected(args);
    if (capacity && path === "encryption:restore_archives") {
      expect(caller).toBe("owner");
      return capacity.restore(args);
    }
    if (capacity && (path === "stories:set_note" || path === "partnerNickname:set_partner_nickname")) {
      expect(caller).toBe("owner");
      const refusal = await capacity.retiredWrite(path, args, mutations[path]);
      if (refusal) return refusal;
    } else if (path === "stories:set_note") {
      const header = sealedHeader(String(args.p_text));
      expect(header.author).toBe(first.userId);
      if (!newCouple) {
        expect(held).toBeUndefined();
        expect(header.couple).toBe(setup.couple);
        await t.run(ctx => requireSealed(ctx, String(args.p_text), {
          userId: first.userId, coupleId: setup.couple, kind: "note", object: first.userId,
          revision: String(args.p_client_operation_id), audience: "s", maxBytes: 480,
        }));
        held = args;
        return { dropped: true };
      }
      // Deliver the exact old bytes while the same author is authorized to post in the new couple.
      if (!held || header.couple !== newCouple) throw new Error("missing held operation or incorrect couple");
      expect((await failure(first.as.mutation(mutations[path], held))).code).toBe("42501");
      refusedNote = true;
    }
    if (path === "dataExport:request_data_export") {
      setMediaEnv();
      vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    }
    if (path === "legacyImport:commit_page") {
      if (!Array.isArray(args.values)) throw new Error("missing replacements");
      for (const wire of args.values) {
        const header = sealedHeader(wire);
        expect(header.imported && header.author === first.userId).toBe(true);
        if (header.audience !== "p" && header.audience !== "s" && header.audience !== "g") {
          throw new Error("unknown audience");
        }
        ++imported[header.audience];
      }
      const stamp = String(args.stamp);
      expect(committed.has(stamp)).toBe(false);
      committed.add(stamp);
      if (current === "thread_messages" && !dropped) {
        // A response can disappear after the transaction is already durable. The retrying
        // client must ask the server where to continue. The old page is no longer writable.
        await user.as.mutation(mutations[path], args);
        await expect(user.as.mutation(mutations[path], args)).rejects.toThrow();
        const count = await t.run(async ctx => (await encryptionAccount(ctx, setup.owner))?.import_progress?.converted);
        expect(count).toBe(14);
        dropped = true;
        return { dropped: true };
      }
    }
    const value = await user.as.mutation(mutations[path], args);
    if (capacity && path === "encryption:enroll_device") await capacity.expireConsumed(String(args.id));
    expectProtected(value);
    if (path === "legacyImport:finish") ended = true;
    return { status: "success", value };
  }

  try {
    for await (const line of replies) {
      const frame = JSON.parse(line) as Frame;
      let reply: unknown;
      if ("event" in frame) {
        reply = {};
        switch (frame.event) {
          case "setup":
            reply = { ...setup, home, otherNote: note, next: next?.userId, capacity: !!capacity };
            break;
          case "signOut":
            if (!capacity) throw new Error("unexpected sign-out");
            await verifyStored({ t, first, second, setup, note });
            capacity.signOut();
            break;
          case "leave":
            await verifyStored({ t, first, second, setup, note });
            expect(await second.as.mutation(api.relationship.leave_relationship, op())).toBe(true);
            break;
          case "join": {
            if (!next) throw new Error("missing new partner");
            vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-relationship-proof");
            const invite = await first.as.mutation(api.pairing.create_pairing_invite, op());
            const joined = await next.as.mutation(api.pairing.accept_pairing_invite, {
              ...op(), p_invite_code: invite.invite_code,
            });
            if (!joined.couple_id || joined.couple_id === setup.couple) throw new Error("missing new couple");
            newCouple = joined.couple_id;
            reply = { couple: newCouple };
            break;
          }
          case "close":
            await verifyStored({ t, first, second, setup, note });
            await t.mutation(internal.admin.operator_ban_user, {
              p_user_id: first.userId, p_operator: "test", p_reason: "synthetic account closure",
            });
            await expect(first.as.query(api.encryption.directory_state, {})).rejects.toThrow();
            closed = true;
            break;
          case "assemble":
            await t.finishAllScheduledFunctions(() => vi.advanceTimersByTime(60_000));
            break;
          case "part": {
            const url = new URL(frame.url);
            const response = await t.fetch(url.pathname + url.search, {
              headers: { "X-Paeonia-Export-Proof": frame.proof },
            });
            expect(response.status).toBe(200);
            reply = Buffer.from(await response.arrayBuffer()).toString("base64");
            break;
          }
          case "revoke":
            await t.run(async ctx => {
              const device = await getByUuid(ctx, "encryption_devices", frame.device);
              if (device?.user_id !== first.userId) throw new Error("missing owner installation");
              await ctx.db.patch(device._id, { revoked_at: new Date().toISOString() });
            });
            revoked = true;
            break;
          case "passed":
            passed = true;
            break;
        }
      } else {
        reply = await call(frame);
      }
      child.stdin.write(JSON.stringify(reply) + "\n");
    }
    const status = await completion;
    if (status !== 0 || !passed) {
      const detail = diagnostics.split("\n").find(line => line.startsWith("Import proof failed"));
      throw new Error((detail ?? "Swift proof exited " + status) + " after " + lastCall);
    }
    expect({ started, ended, denied, dropped, messagePages }).toEqual({
      started: 2, ended: true, denied: 2, dropped: true, messagePages: [12, 2],
    });
    expect(mediaPages).toBeGreaterThan(0);
    expect(imported).toEqual({ p: 4, s: 23, g: 4 });
    if (capacity) {
      capacity.verify();
    } else if (next) {
      expect(refusedNote && refusedApproval).toBe(true);
      console.info("Verified three people, two relationships, refused old note and approval, new note and author-only export.");
    } else {
      expect(closed && revoked).toBe(true);
      console.info(
        "Verified two new vaults, 28 rows (4 personal, 23 shared, 4 gated signed fields), " +
        "12+2 message pages, lost commit, release, HTTP/live reads and closed-account exports " +
        "on approved, fresh and revoked phones.",
      );
    }
  } finally {
    vi.useRealTimers();
    vi.unstubAllEnvs();
    child.stdin.end();
    if (child.exitCode === null) child.kill();
    await completion;
    rmSync(home, { recursive: true, force: true });
  }
});

async function verifyStored({ t, first, second, setup, note }: Awaited<ReturnType<typeof fixture>>) {
  const saved = await t.run(async ctx => {
    const account = await encryptionAccount(ctx, setup.owner);
    return {
      complete: account?.import_phase === "complete" && !!account.import_revision && !account.import_progress,
      profile: await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", setup.owner)).unique(),
      notes: await ctx.db.query("couple_notes").collect(),
      chat: await ctx.db.query("thread_messages").collect(),
      answers: await ctx.db.query("daily_question_answers").collect(),
      interrupted: await ctx.db.query("piccante_retired_hides").collect(),
      results: await ctx.db.query("piccante_results").collect(),
      searchable: await ctx.db.query("daily_answer_text").collect(),
      selections: await ctx.db.query("daily_answer_partner_choice").collect(),
      operations: await ctx.db.query("client_operations").collect(),
    };
  });
  expect(saved.complete).toBe(true);
  expect(JSON.stringify(saved).includes(setup.marker)).toBe(false);
  expect(saved.profile?.display_name).toBeUndefined();
  expect(sealedHeader(saved.profile!.sealed_display_name!)).toMatchObject({ audience: "p", imported: true });
  expect(sealedHeader(saved.profile!.shared_display_name!)).toMatchObject({
    kind: "shared_profile_name", audience: "s", imported: false, author: first.userId,
  });
  expect(saved.notes.find(row => row.user_id === second.userId)?.text === note).toBe(true);
  const own = saved.notes.find(row => row.user_id === first.userId)!;
  expect(sealedHeader(own.text)).toMatchObject({ audience: "s", imported: true, author: first.userId });
  await expect(first.as.mutation(api.stories.set_note, {
    ...op(), p_client_operation_id: own.text_revision!, p_text: own.text,
  })).rejects.toThrow();
  expect(saved.chat).toHaveLength(14);
  for (const row of saved.chat) {
    expect(row.body).toBeUndefined();
    expect(sealedHeader(row.sealed_body!)).toMatchObject({
      kind: "thread_body", imported: true, object: row.id, author: first.userId, revision: row.body_revision,
    });
  }
  expect(saved.results).toHaveLength(0);
  expect(saved.interrupted).toHaveLength(2);
  const ownHide = saved.interrupted.find(row => row.user_id === first.userId)!;
  expect(ownHide.tile).toBeUndefined();
  expect(ownHide.note).toBeUndefined();
  expect(sealedHeader(ownHide.sealed_choice!)).toMatchObject({
    kind: "piccante_interrupted", imported: true, audience: "p", author: first.userId,
    object: ownHide.game_id + ":1", revision: ownHide.revision,
  });
  expect(saved.interrupted.find(row => row.user_id === second.userId)?.note === note).toBe(true);
  expect(saved.searchable).toHaveLength(0);
  expect(saved.selections).toHaveLength(0);
  const earlier = saved.answers.find(row => row.user_id === first.userId)!;
  const fresh = saved.answers.find(row => row.user_id === second.userId)!;
  expect(sealedHeader(earlier.sealed_text!)).toMatchObject({ audience: "g", imported: true, kind: "daily_text" });
  expect(sealedHeader(earlier.sealed_partner_choice!)).toMatchObject({ audience: "g", imported: true, kind: "daily_partner" });
  expect(sealedHeader(fresh.sealed_text!)).toMatchObject({ audience: "g", imported: false, kind: "daily_text" });
}
