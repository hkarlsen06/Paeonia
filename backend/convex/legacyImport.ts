import { v } from "convex/values";
import { query } from "./_generated/server";
import { sha256Hex } from "./lib/crypto";
import type { ReaderCtx } from "./lib/db";
import { decoded, encryptionAccount, refuseEncryption, requireSealed, sealedHeader } from "./lib/encryption";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { newUuid, uuidArg } from "./lib/ids";
import { stableStringify } from "./lib/json";
import { requireImportScope } from "./lib/legacyAuthorization";
import { dailySources } from "./lib/legacyDaily";
import { gameSources } from "./lib/legacyGames";
import { personalSources } from "./lib/legacyPersonal";
import { planSources } from "./lib/legacyPlans";
import type { ImportEdit, ImportScope, LegacySource } from "./lib/legacySource";

const sources: Record<string, LegacySource> = { ...personalSources, ...planSources, ...dailySources, ...gameSources };
const order = Object.keys(sources);
const end = "finished";

/** No caller-selected row or scope. Changing devices or relationships starts a new scan.
 * Already converted rows are ineligible, even after a lost response. */
export const begin = mutation({
  args: { proof: v.string() },
  handler: async (ctx, { proof }) => {
    const scope = await requireImportScope(ctx, proof, "begin", true);
    const account = await encryptionAccount(ctx, scope.userId);
    if (!account) return refuseEncryption();
    const { device, epoch } = sealedHeader(proof);
    const previous = account.import_progress;
    if (account.import_phase === "active" && previous?.device === device &&
        previous.epoch_id === (epoch ?? undefined) && previous.couple_id === (scope.coupleId ?? undefined)) return null;
    await ctx.db.patch(account._id, {
      import_phase: "active",
      import_progress: {
        device, couple_id: scope.coupleId ?? undefined, epoch_id: epoch ?? undefined,
        source: order[0]!, nonce: newUuid(), converted: 0, unavailable: 0,
      },
    });
    return null;
  },
});

async function snapshot(ctx: ReaderCtx, scope: ImportScope) {
  const account = await encryptionAccount(ctx, scope.userId);
  const state = account?.import_progress;
  if (!state || !account) return refuseEncryption();
  const index = order.indexOf(state.source);
  const done = state.source === end;
  if (!done && index < 0) return refuseEncryption();
  const source = sources[state.source];
  const { ids, cursor } = done ? { ids: [], cursor: null } : await source!.scan(ctx, scope, state.cursor ?? null);
  const edits: ImportEdit[] = [];
  let unavailable = 0;
  for (const id of ids) {
    const revision = uuidArg((await sha256Hex(state.nonce + "." + id)).slice(0, 32));
    // The public revision cannot seed the commitment salts. Keep them stable
    // while the device works on this page, then discard the nonce at commit.
    const entropy = state.source === "piccante_games" || state.source === "piccante_results"
      ? await sha256Hex(state.nonce + ":entropy:" + id) : undefined;
    const edit = await source!.read(ctx, scope, id, revision, entropy);
    if (!edit) continue;
    if ("unsupported" in edit) ++unavailable;
    else edits.push(edit);
  }
  const fields = edits.flatMap(edit => edit.fields);
  // A cursor is opaque. Re-scan inside the write transaction and compare the rows
  // and values, independent of how the database encodes its continuation.
  const stamp = await sha256Hex(stableStringify({
    nonce: state.nonce, source: state.source, ids, fields, unavailable, more: cursor !== null,
  }));
  const page = { source: state.source, done, stamp, fields, converted: state.converted, unavailable: state.unavailable };
  const next = cursor === null ? order[index + 1] ?? end : state.source;
  return { id: account._id, edits, page, state, cursor, next, unavailable };
}

export const read_page = query({
  args: { proof: v.string() },
  handler: async (ctx, { proof }) => {
    const scope = await requireImportScope(ctx, proof, "read");
    return (await snapshot(ctx, scope)).page;
  },
});

export const commit_page = mutation({
  args: { proof: v.string(), stamp: v.string(), values: v.array(v.string()) },
  handler: async (ctx, { proof, stamp, values }) => {
    if (!/^[a-f0-9]{64}$/.test(stamp)) return refuseEncryption();
    const scope = await requireImportScope(ctx, proof, "commit:" + stamp);
    const { id, edits, page, state, cursor, next, unavailable } = await snapshot(ctx, scope);
    if (page.done || page.stamp !== stamp) return fail("40001", "import page changed");
    if (values.length !== page.fields.length) return refuseEncryption();
    for (const [i, field] of page.fields.entries()) {
      const header = await requireSealed(ctx, values[i]!, {
        userId: scope.userId, coupleId: field.audience === "p" ? null : scope.coupleId,
        kind: field.kind, object: field.object, revision: field.revision, audience: field.audience,
        maxBytes: field.maxBytes, imported: true,
      });
      const length = field.encoding === "base64" ? decoded(field.value).length : new TextEncoder().encode(field.value).length;
      if (header.device !== state.device || header.size !== length) return refuseEncryption();
    }
    let offset = 0;
    for (const edit of edits) {
      await edit.apply(ctx, values.slice(offset, offset + edit.fields.length));
      offset += edit.fields.length;
    }
    await ctx.db.patch(id, { import_progress: {
      ...state, source: next, nonce: newUuid(), cursor: cursor ?? undefined,
      converted: state.converted + edits.length, unavailable: state.unavailable + unavailable,
    } });
    return null;
  },
});

export const finish = mutation({
  args: { proof: v.string(), unavailable_files: v.number() },
  handler: async (ctx, { proof, unavailable_files }) => {
    if (!Number.isSafeInteger(unavailable_files) || unavailable_files < 0) return refuseEncryption();
    const scope = await requireImportScope(ctx, proof, "finish:" + unavailable_files);
    const account = await encryptionAccount(ctx, scope.userId);
    if (!account?.import_progress || account.import_progress.source !== end) return refuseEncryption();
    const unavailable = unavailable_files + account.import_progress.unavailable;
    await ctx.db.patch(account._id, {
      import_phase: unavailable > 0 ? "offered" : "complete", import_progress: undefined,
      import_revision: newUuid(),
    });
    return { unavailable };
  },
});
