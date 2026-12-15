import { getByUuid } from "./db";
import { sealedHeader } from "./encryption";
import { activeImportCouple, field, importPage, noImports, unsupportedImport, type LegacySource } from "./legacySource";
import { normalizePlace, type Place } from "./places";
import { charLength } from "./text";
import { MAX_TOGETHER_ITEM_TITLE_CODE_POINTS } from "./visits";

function text(value: string, limit: number): boolean {
  return !!value.trim() && charLength(value) <= limit && !value.trimStart().startsWith("p1.");
}

// Rebuild the supported place fields. The encrypted decoder expects a bounded JSON object.
function placeJSON(place: Place): string | null {
  try {
    const clean = normalizePlace({
      ...place, name: place.name.trim(), city: place.city?.trim(), country_code: place.country_code?.trim(),
    }, "import");
    if (clean) {
      const json = JSON.stringify(clean);
      if (new TextEncoder().encode(json).length <= 1024) return json;
    }
  } catch {
    // A malformed old place is counted, never disclosed in a migration error.
  }
  return null;
}

// Shared edits have a last editor on the row, not a write history for each field. Preserve
// that attribution and the original timestamps. The import is recorded separately.
export const planSources = {
  memories: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("memories").withIndex("by_couple_id", q => q.eq("couple_id", couple))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("memories", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.deleted_at || row.moderation_status !== "visible" || row.last_edited_by_user_id !== scope.userId ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      const title = !(row.title_revision && row.title.startsWith("p1."));
      if (!title && !row.place) return null;
      if (title && (row.title_revision || !text(row.title, 160))) return unsupportedImport;
      const place = row.place && placeJSON(row.place);
      if (row.place && (!place || row.sealed_place || row.place_revision)) return unsupportedImport;
      const fields = [];
      if (title) fields.push(field("memory_title", row.title_object ?? row.id, revision, row.title, 640));
      if (place) fields.push(field("memory_place", row.id, revision, place, 1024));
      return {
        fields,
        apply: async (write, sealed) => {
          await write.db.patch(row._id, {
            ...(title && { title: sealed[0], title_revision: revision }),
            ...(place && { place: undefined, sealed_place: sealed[title ? 1 : 0], place_revision: revision }),
          });
        },
      };
    },
  },
  memory_notes: {
    async scan(ctx, scope, cursor) {
      if (!scope.coupleId || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("memory_notes")
        .withIndex("by_user_id_updated_at", q => q.eq("user_id", scope.userId)).paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("memory_notes", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.deleted_at || row.moderation_status !== "visible" || row.user_id !== scope.userId ||
          (row.body_revision && row.body.startsWith("p1."))) return null;
      const memory = await getByUuid(ctx, "memories", row.memory_id);
      if (!memory || memory.deleted_at || memory.moderation_status !== "visible" ||
          !await activeImportCouple(ctx, scope, memory.couple_id)) return null;
      if (row.body_revision || !text(row.body, 4000)) return unsupportedImport;
      return {
        fields: [field("memory_note", row.memory_id, revision, row.body, 16_000)],
        apply: (write, [body]) => write.db.patch(row._id, { body, body_revision: revision }),
      };
    },
  },
  visits: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("visits")
        .withIndex("by_couple_id_deleted_at_end_date", q => q.eq("couple_id", couple).eq("deleted_at", undefined))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("visits", id);
      const row = key && await ctx.db.get(key);
      if (!row?.place || row.deleted_at || row.last_edited_by_user_id !== scope.userId ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      const place = placeJSON(row.place);
      if (!place || row.sealed_place || row.place_revision) return unsupportedImport;
      return {
        fields: [field("visit_place", row.id, revision, place, 1024)],
        apply: (write, [sealed_place]) => write.db.patch(row._id, { place: undefined, sealed_place, place_revision: revision }),
      };
    },
  },
  together_list_items: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("together_list_items")
        .withIndex("by_couple_id_deleted_at", q => q.eq("couple_id", couple).eq("deleted_at", undefined))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id) {
      const key = ctx.db.normalizeId("together_list_items", id);
      const row = key && await ctx.db.get(key);
      // Checking an item off changes last_edited_by_user_id, never the author of its immutable title.
      if (!row || row.deleted_at || row.added_by_user_id !== scope.userId ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      // Immutable items have no revision column. A literal legacy prefix alone is not an envelope.
      if (row.title.startsWith("p1.")) {
        try {
          const header = sealedHeader(row.title);
          if (header.kind === "together_item" && header.author === row.added_by_user_id &&
              header.couple === row.couple_id && header.object === row.id && header.revision === row.id) return null;
        } catch {
          return unsupportedImport;
        }
        return unsupportedImport;
      }
      if (!text(row.title, MAX_TOGETHER_ITEM_TITLE_CODE_POINTS)) return unsupportedImport;
      return {
        fields: [field("together_item", row.id, row.id, row.title, MAX_TOGETHER_ITEM_TITLE_CODE_POINTS * 4)],
        apply: (write, [title]) => write.db.patch(row._id, { title }),
      };
    },
  },
  countdowns: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("countdowns")
        .withIndex("by_couple_id_deleted_at", q => q.eq("couple_id", couple).eq("deleted_at", undefined))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("countdowns", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.deleted_at || row.last_edited_by_user_id !== scope.userId ||
          (row.title_revision && row.title.startsWith("p1.")) ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      if (row.title_revision || !text(row.title, 40)) return unsupportedImport;
      return {
        fields: [field("countdown_title", row.id, revision, row.title, 160)],
        apply: (write, [title]) => write.db.patch(row._id, { title, title_revision: revision }),
      };
    },
  },
  call_plans: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("call_plans").withIndex("by_couple_id", q => q.eq("couple_id", couple))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("call_plans", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.title === undefined || (row.title_revision && row.title.startsWith("p1.")) ||
          row.saved_by_user_id !== scope.userId ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      if (row.title_revision || !text(row.title, 40)) return unsupportedImport;
      return {
        fields: [field("call_plan_title", row.id, revision, row.title, 160)],
        apply: (write, [title]) => write.db.patch(row._id, { title, title_revision: revision }),
      };
    },
  },
} satisfies Record<string, LegacySource>;
